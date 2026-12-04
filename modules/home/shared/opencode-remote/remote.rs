use std::env;
use std::fs::{self, File, OpenOptions};
use std::io::{Read, Write};
use std::net::{TcpListener, TcpStream};
use std::os::fd::AsRawFd;
use std::os::unix::fs::{DirBuilderExt, OpenOptionsExt, symlink};
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::thread;
use std::time::Duration;

type Result<T> = std::result::Result<T, Box<dyn std::error::Error>>;

unsafe extern "C" {
    fn flock(fd: i32, operation: i32) -> i32;
    fn gethostname(name: *mut std::ffi::c_char, length: usize) -> i32;
    fn mkdtemp(template: *mut std::ffi::c_char) -> *mut std::ffi::c_char;
}

fn source_host() -> Result<String> {
    let mut bytes = [0u8; 256];
    if unsafe { gethostname(bytes.as_mut_ptr().cast(), bytes.len()) } != 0 {
        return Err(std::io::Error::last_os_error().into());
    }
    let length = bytes.iter().position(|byte| *byte == 0).ok_or("hostname is too long")?;
    Ok(std::str::from_utf8(&bytes[..length])?.split('.').next().unwrap().to_owned())
}

fn output(program: &str, arguments: &[&str], input: Option<&[u8]>) -> Result<Vec<u8>> {
    let mut child = Command::new(program)
        .args(arguments)
        .stdin(if input.is_some() { Stdio::piped() } else { Stdio::null() })
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()?;
    // A reader thread is necessary for bundles larger than a pipe's buffer.
    // wait_with_output drains stdout while this thread supplies stdin.
    let writer = input.map(|bytes| {
        let bytes = bytes.to_vec();
        let mut stdin = child.stdin.take().unwrap();
        thread::spawn(move || stdin.write_all(&bytes))
    });
    let result = child.wait_with_output()?;
    if let Some(writer) = writer {
        let written = writer.join().map_err(|_| "stdin writer failed")?;
        if result.status.success() { written?; }
    }
    if !result.status.success() {
        return Err(format!("{program} failed: {}", String::from_utf8_lossy(&result.stderr)).into());
    }
    Ok(result.stdout)
}

fn text(program: &str, arguments: &[&str], input: Option<&[u8]>) -> Result<String> {
    Ok(String::from_utf8(output(program, arguments, input)?)?.trim_end().to_owned())
}

fn session_export(session: &str, destination: &Path) -> Result<Vec<u8>> {
    // OpenCode can exit before a large piped stdout has drained. A regular
    // file avoids truncated JSON and also keeps the transfer private on disk.
    let file = OpenOptions::new().write(true).create_new(true).mode(0o600).open(destination)?;
    let result = Command::new("opencode").args(["session", "export", session])
        .stdin(Stdio::null()).stdout(file).stderr(Stdio::piped()).output()?;
    if !result.status.success() { return Err(String::from_utf8_lossy(&result.stderr).into_owned().into()); }
    if fs::metadata(destination)?.len() > 64 * 1024 * 1024 { return Err("session export exceeds 64 MiB".into()); }
    Ok(fs::read(destination)?)
}

fn string(path: &Path) -> Result<&str> {
    path.to_str().ok_or_else(|| "non-UTF-8 paths are not supported".into())
}

fn jq(json: &[u8], expression: &str) -> Result<String> {
    text("jq", &["-er", expression], Some(json))
}

fn json(arguments: &[&str]) -> Result<Vec<u8>> {
    output("jq", &[&["-cn"].as_slice(), arguments].concat(), None)
}

fn hash(bytes: &[u8]) -> Result<String> {
    text("git", &["hash-object", "--stdin"], Some(bytes))
}

fn valid_hash(value: &str) -> bool {
    value.len() == 40 && value.bytes().all(|byte| byte.is_ascii_hexdigit() && !byte.is_ascii_uppercase())
}

fn check_hash(value: &str) -> Result<()> {
    if !valid_hash(value) { return Err("expected a lowercase 40-character checkpoint ID".into()); }
    Ok(())
}

fn private_directory(path: &Path) -> Result<()> {
    fs::DirBuilder::new().recursive(true).mode(0o700).create(path)?;
    Ok(())
}

fn private_file(path: &Path, bytes: &[u8]) -> Result<()> {
    OpenOptions::new().write(true).create_new(true).mode(0o600).open(path)?.write_all(bytes)?;
    Ok(())
}

struct Temporary(PathBuf);

impl Temporary {
    fn new(parent: &Path) -> Result<Self> {
        private_directory(parent)?;
        // Clock resolution is not sufficient to distinguish concurrent tests
        // or transfers. mkdtemp atomically chooses and creates a private name.
        let mut template = std::ffi::CString::new(string(&parent.join(".transfer-XXXXXX"))?)?.into_bytes_with_nul();
        if unsafe { mkdtemp(template.as_mut_ptr().cast()) }.is_null() {
            return Err(std::io::Error::last_os_error().into());
        }
        let path = PathBuf::from(std::str::from_utf8(&template[..template.len() - 1])?);
        Ok(Self(path))
    }
}

impl Drop for Temporary {
    fn drop(&mut self) { let _ = fs::remove_dir_all(&self.0); }
}

fn git(directory: &Path, arguments: &[&str], input: Option<&[u8]>) -> Result<String> {
    text("git", &[&["-C", string(directory)?, "-c", "core.hooksPath=/dev/null", "-c", "core.fsmonitor=false"].as_slice(), arguments].concat(), input)
}

fn repository(origin: &str) -> Result<String> {
    let origin = origin.trim();
    let without_scheme = origin.strip_prefix("https://").or_else(|| origin.strip_prefix("ssh://"));
    let value = if let Some(value) = without_scheme {
        value.rsplit_once('@').map_or(value, |(_, path)| path).to_owned()
    } else if let Some((host, path)) = origin.split_once(':') {
        if !host.contains('/') && !path.starts_with('/') {
            format!("{}/{}", host.rsplit('@').next().unwrap(), path)
        } else { return Err("origin must be an HTTPS or SSH repository URL".into()); }
    } else { return Err("origin must be an HTTPS or SSH repository URL".into()); };
    let value = value.trim_end_matches('/').trim_end_matches(".git");
    if value.contains(['\n', '\r', '?', '#']) || !value.contains('/') {
        return Err("invalid repository URL".into());
    }
    Ok(value.to_owned())
}

fn config() -> Result<Vec<u8>> {
    let path = env::var_os("OPENCODE_REMOTE_CONFIG").map(PathBuf::from).unwrap_or_else(|| {
        env::var_os("XDG_CONFIG_HOME").map(PathBuf::from)
            .unwrap_or_else(|| PathBuf::from(env::var_os("HOME").unwrap()).join(".config"))
            .join("opencode/remote.json")
    });
    Ok(fs::read(path)?)
}

fn remote(configuration: &[u8], arguments: &[&str], input: Option<&[u8]>) -> Result<Vec<u8>> {
    let host = jq(configuration, ".host | select(test(\"^[a-zA-Z0-9_.@-]+$\") and (startswith(\"-\") | not))")?;
    if arguments.iter().any(|argument| !argument.bytes().all(|byte| byte.is_ascii_alphanumeric() || byte == b'-')) {
        return Err("unsafe remote argument".into());
    }
    output("ssh", &[&["-o", "BatchMode=yes", "-o", "ConnectTimeout=10", &host, "/run/current-system/sw/bin/opencode-remote", "host"].as_slice(), arguments].concat(), input)
}

fn upload(configuration: &[u8], id: &str, checkpoint: &str, archive: &Path) -> Result<Vec<u8>> {
    let host = jq(configuration, ".host | select(test(\"^[a-zA-Z0-9_.@-]+$\") and (startswith(\"-\") | not))")?;
    check_hash(id)?;
    check_hash(checkpoint)?;
    let result = Command::new("ssh").args(["-o", "BatchMode=yes", "-o", "ConnectTimeout=10", &host,
        "/run/current-system/sw/bin/opencode-remote", "host", "receive", id, checkpoint])
        .stdin(File::open(archive)?).stdout(Stdio::piped()).stderr(Stdio::piped()).output()?;
    if !result.status.success() { return Err(String::from_utf8_lossy(&result.stderr).into_owned().into()); }
    Ok(result.stdout)
}

fn bundle(directory: &Path, temporary: &Path, id: &str, branch: &str, head: &str, host: &str) -> Result<String> {
    let index = temporary.join("index");
    let real_index = PathBuf::from(git(directory, &["rev-parse", "--path-format=absolute", "--git-path", "index"], None)?);
    if real_index.exists() { fs::copy(&real_index, &index)?; }
    let snapshot_git = |arguments: &[&str]| -> Result<String> {
        let result = Command::new("git").arg("-C").arg(directory)
            .args(["-c", "core.hooksPath=/dev/null", "-c", "core.fsmonitor=false"])
            .args(arguments).env("GIT_INDEX_FILE", &index).output()?;
        if !result.status.success() { return Err(String::from_utf8_lossy(&result.stderr).into_owned().into()); }
        Ok(String::from_utf8(result.stdout)?.trim_end().to_owned())
    };
    if !index.exists() { snapshot_git(&["read-tree", "HEAD"])?; }
    snapshot_git(&["add", "-A"])?;
    let tree = snapshot_git(&["write-tree"])?;
    let home = env::var("HOME")?;
    let recorded = directory.strip_prefix(&home).map(|path| format!("~/{}", path.display())).unwrap_or_else(|_| directory.display().to_string());
    let message = format!("wip: {id}\n\nWt-Path: {recorded}\nWt-Branch: {branch}\nWt-Host: {host}\n");
    // A fixed commit time deduplicates repeated checkpoints of unchanged files.
    let date = git(directory, &["show", "-s", "--format=%cI", "HEAD"], None)?;
    let mut commit = Command::new("git").arg("-C").arg(directory)
        .args(["-c", "commit.gpgsign=false", "commit-tree", &tree, "-p", head])
        .env("GIT_AUTHOR_DATE", &date).env("GIT_COMMITTER_DATE", &date)
        .stdin(Stdio::piped()).stdout(Stdio::piped()).stderr(Stdio::piped()).spawn()?;
    commit.stdin.take().unwrap().write_all(message.as_bytes())?;
    let result = commit.wait_with_output()?;
    if !result.status.success() { return Err(String::from_utf8_lossy(&result.stderr).into_owned().into()); }
    let snapshot = String::from_utf8(result.stdout)?.trim().to_owned();
    let reference = format!("refs/opencode-remote/{id}");
    git(directory, &["update-ref", &reference, &snapshot], None)?;
    git(directory, &["bundle", "create", string(&temporary.join("repo.bundle"))?, &reference], None)?;
    Ok(snapshot)
}

fn idle(session: &str) -> Result<()> {
    let active = output("opencode", &["api", "get", "/api/session/active"], None)?;
    let expression = format!("(.data | has(\"{session}\")) | not");
    jq(&active, &expression)?;
    Ok(())
}

fn check_session(session: &str) -> Result<()> {
    if !session.starts_with("ses_") || !session.bytes().all(|byte| byte.is_ascii_alphanumeric() || byte == b'_') {
        return Err("invalid session ID".into());
    }
    Ok(())
}

fn push(configuration: &[u8], session: Option<&str>, automatic: bool) -> Result<()> {
    let directory = match text("git", &["rev-parse", "--show-toplevel"], None) {
        Ok(directory) => PathBuf::from(directory),
        Err(_) if automatic => return Ok(()),
        Err(error) => return Err(error),
    };
    let origin = match git(&directory, &["remote", "get-url", "origin"], None).and_then(|origin| repository(&origin)) {
        Ok(origin) => origin,
        Err(_) if automatic => return Ok(()),
        Err(error) => return Err(error),
    };
    if automatic {
        let allowed = output("jq", &["-r", "--arg", "repository", &origin,
            ".allowRepositories | index($repository) != null"], Some(configuration))?;
        if allowed != b"true\n" { return Ok(()); }
    }
    // Manual and idle-triggered uploads can overlap. A worktree-local lock
    // keeps one transfer's temporary ref from changing under another bundle.
    let git_directory = PathBuf::from(git(&directory, &["rev-parse", "--absolute-git-dir"], None)?);
    let _lock = lock(&git_directory.join("opencode-remote"))?;
    let host = source_host()?;
    let identity = format!("{origin}\n{host}\n{}", directory.display());
    let id = hash(identity.as_bytes())?;
    let branch = git(&directory, &["symbolic-ref", "--short", "HEAD"], None)?;
    let head = git(&directory, &["rev-parse", "HEAD"], None)?;
    let temporary = Temporary::new(&env::temp_dir())?;
    let mut session_bytes = b"null\n".to_vec();
    let mut session_updated = None;
    if let Some(session) = session {
        check_session(session)?;
        idle(session)?;
        let information = output("opencode", &["api", "get", &format!("/api/session/{session}")], None)?;
        let session_directory = jq(&information, ".data.location.directory")?;
        if fs::canonicalize(&session_directory)? != fs::canonicalize(&directory)? {
            return Err("session belongs to a different directory".into());
        }
        jq(&information, ".data.parentID == null")?;
        session_updated = Some(jq(&information, ".data.time.updated")?);
        session_bytes = session_export(session, &temporary.0.join("session.json"))?;
        // Verify that the CLI returned a transfer, not a status message or error.
        jq(&session_bytes, ".info.id and (.messages | type == \"array\")")?;
    }
    if session.is_none() { private_file(&temporary.0.join("session.json"), &session_bytes)?; }

    let snapshot = bundle(&directory, &temporary.0, &id, &branch, &head, &host)?;
    if let Some(session) = session {
        idle(session)?;
        let information = output("opencode", &["api", "get", &format!("/api/session/{session}")], None)?;
        if Some(jq(&information, ".data.time.updated")?) != session_updated {
            return Err("session changed while checkpointing; wait until idle and retry".into());
        }
    }
    let session_hash = hash(&session_bytes)?;
    let metadata = json(&["--arg", "id", &id, "--arg", "repository", &origin,
        "--arg", "branch", &branch, "--arg", "head", &head,
        "--arg", "snapshot", &snapshot, "--arg", "sourceHost", &host,
        "--arg", "sourceDirectory", string(&directory)?, "--arg", "sessionHash", &session_hash,
        "{version:1,id:$id,repository:$repository,branch:$branch,head:$head,snapshot:$snapshot,sourceHost:$sourceHost,sourceDirectory:$sourceDirectory,sessionHash:$sessionHash}"])?;
    let checkpoint = hash(&metadata)?;
    private_file(&temporary.0.join("metadata.json"), &metadata)?;
    let archive = temporary.0.join("packet.tar");
    output("tar", &["-C", string(&temporary.0)?, "-cf", string(&archive)?, "metadata.json", "session.json", "repo.bundle"], None)?;
    let response = upload(configuration, &id, &checkpoint, &archive)?;
    jq(&response, ".stored == true")?;
    println!("Checkpoint {checkpoint} uploaded for {origin} ({branch}).\nSandbox: {id}\nContinue: wt sandbox connect {id}");
    Ok(())
}

fn host_configuration() -> Result<Vec<u8>> {
    Ok(fs::read("/etc/opencode-sandboxes.json")?)
}

fn lock(root: &Path) -> Result<File> {
    private_directory(root)?;
    let file = OpenOptions::new().read(true).write(true).create(true).truncate(false).mode(0o600).open(root.join("lock"))?;
    if unsafe { flock(file.as_raw_fd(), 2) } != 0 { return Err(std::io::Error::last_os_error().into()); }
    Ok(file)
}

fn receive(root: &Path, id: &str, checkpoint: &str, input: impl Read) -> Result<()> {
    check_hash(id)?;
    check_hash(checkpoint)?;
    let temporary = Temporary::new(&root.join("incoming"))?;
    let archive = temporary.0.join("packet.tar");
    let mut file = OpenOptions::new().write(true).create_new(true).mode(0o600).open(&archive)?;
    let size = std::io::copy(&mut input.take(2 * 1024 * 1024 * 1024 + 1), &mut file)?;
    if size > 2 * 1024 * 1024 * 1024 { return Err("checkpoint exceeds 2 GiB".into()); }
    extract(&archive, &temporary.0)?;
    let metadata = fs::read(temporary.0.join("metadata.json"))?;
    jq(&metadata, ".version == 1 and (.id | type == \"string\") and (.branch | type == \"string\") and (.repository | type == \"string\")")?;
    if hash(&metadata)? != checkpoint || jq(&metadata, ".id")? != id {
        return Err("checkpoint metadata does not match its ID".into());
    }
    for key in ["head", "snapshot", "sessionHash"] { check_hash(&jq(&metadata, &format!(".{key}"))?)?; }
    if hash(&fs::read(temporary.0.join("session.json"))?)? != jq(&metadata, ".sessionHash")? {
        return Err("session checksum mismatch".into());
    }
    text("git", &["check-ref-format", "--branch", &jq(&metadata, ".branch")?], None)?;
    // Store objects once per worktree, not a complete history bundle per turn.
    // This bare repository is never checked out or given origin credentials.
    let repository = root.join("repositories").join(id);
    private_directory(&repository)?;
    if !repository.join("HEAD").exists() {
        git(&repository, &["init", "--bare", "--object-format=sha1"], None)?;
    }
    let reference = format!("refs/checkpoints/{checkpoint}");
    let snapshot = jq(&metadata, ".snapshot")?;
    let bundle_path = temporary.0.join("repo.bundle");
    let source_ref = format!("refs/opencode-remote/{id}");
    if git(&repository, &["bundle", "list-heads", string(&bundle_path)?, &source_ref], None)? != format!("{snapshot} {source_ref}") {
        return Err("bundle does not match checkpoint metadata".into());
    }
    git(&repository, &["-c", "fetch.recurseSubmodules=false", "-c", "fetch.fsckObjects=true", "fetch", "--no-tags", "--no-auto-maintenance", "--no-write-fetch-head",
        string(&bundle_path)?, &source_ref], None)?;
    if git(&repository, &["rev-parse", &format!("{snapshot}^")], None)? != jq(&metadata, ".head")? {
        return Err("bundle does not match checkpoint metadata".into());
    }
    git(&repository, &["update-ref", &reference, &snapshot], None)?;
    fs::remove_file(temporary.0.join("repo.bundle"))?;
    fs::remove_file(archive)?;
    let directory = root.join("checkpoints").join(id);
    private_directory(&directory)?;
    let destination = directory.join(checkpoint);
    if !destination.exists() { fs::rename(&temporary.0, &destination)?; }
    let latest = directory.join("latest.new");
    if latest.exists() { fs::remove_file(&latest)?; }
    private_file(&latest, checkpoint.as_bytes())?;
    fs::rename(latest, directory.join("latest"))?;
    println!("{{\"stored\":true}}");
    Ok(())
}

fn active(slot: u64) -> bool {
    Command::new("systemctl").args(["is-active", "--quiet", &format!("microvm@opencode-{slot}.service")])
        .status().is_ok_and(|status| status.success())
}

fn stop_slot(slot: u64) -> Result<()> {
    output("systemctl", &["stop", &format!("microvm@opencode-{slot}.service"),
        &format!("microvm-virtiofsd@opencode-{slot}.service")], None)?;
    Ok(())
}

fn extract(archive: &Path, directory: &Path) -> Result<()> {
    for name in ["metadata.json", "session.json", "repo.bundle"] {
        let destination = directory.join(name);
        let file = OpenOptions::new().write(true).create_new(true).mode(0o600).open(&destination)?;
        let result = Command::new("tar").args(["-xOf", string(archive)?, name])
            .stdin(Stdio::null()).stdout(file).stderr(Stdio::piped()).output()?;
        if !result.status.success() { return Err("invalid checkpoint archive".into()); }
        if name.ends_with(".json") && fs::metadata(destination)?.len() > 64 * 1024 * 1024 {
            return Err("checkpoint JSON exceeds 64 MiB".into());
        }
    }
    Ok(())
}

fn open_export(directory: &Path, name: &str) -> Result<File> {
    // The share's root is fixed, but the guest controls its children. Refuse
    // symlinks before opening and avoid blocking on a guest-created FIFO.
    #[cfg(target_os = "linux")]
    const FLAGS: i32 = 0x20000 | 0x800;
    #[cfg(not(target_os = "linux"))]
    const FLAGS: i32 = 0x100 | 0x4;
    let file = OpenOptions::new().read(true).custom_flags(FLAGS).open(directory.join(name))?;
    if !file.metadata()?.is_file() { return Err("remote export is not a regular file".into()); }
    Ok(file)
}

fn export(root: &Path, slots: u64, id: &str) -> Result<()> {
    let response = start(root, slots, id)?;
    let address = jq(&response, ".address")?;
    let password = jq(&response, ".password")?;
    let session = jq(&response, ".session")?;
    let checkpoint = jq(&response, ".checkpoint")?;
    let idle = || -> Result<()> {
        jq(&http(&address, &password, "/api/session/active", None)?, ".data | length == 0")?;
        jq(&http(&address, &password, "/api/shell", None)?, ".data | length == 0")?;
        Ok(())
    };
    idle()?;
    let temporary = Temporary::new(&root.join("incoming"))?;
    let command = r#"set -eu
cd /workspace
temporary=$(mktemp -d)
trap 'rm -rf "$temporary"' EXIT
index=$(git rev-parse --git-path index)
test ! -f "$index" || cp "$index" "$temporary/index"
export GIT_INDEX_FILE="$temporary/index"
test -f "$GIT_INDEX_FILE" || git read-tree HEAD
git add -A
tree=$(git write-tree)
head=$(git rev-parse HEAD)
snapshot=$(git -c commit.gpgsign=false commit-tree "$tree" -p "$head" -m 'wip: remote continuation')
git update-ref refs/opencode-remote/return "$snapshot"
git bundle create /var/lib/opencode/return.bundle refs/opencode-remote/return
printf '%s' "$snapshot" > /var/lib/opencode/return-snapshot
"#;
    let body = temporary.0.join("shell.json");
    private_file(&body, &json(&["--arg", "command", command, "{command:$command,cwd:\"/workspace\",timeout:60000}"])?)?;
    let shell = http(&address, &password, "/api/shell", Some(&body))?;
    let shell_id = jq(&shell, ".data.id | select(test(\"^[a-zA-Z0-9_]+$\"))")?;
    let mut finished = false;
    for _ in 0..300 {
        let information = http(&address, &password, &format!("/api/shell/{shell_id}"), None)?;
        if jq(&information, ".data.status")? != "running" {
            jq(&information, ".data.exit == 0")?;
            finished = true;
            break;
        }
        thread::sleep(Duration::from_millis(250));
    }
    if !finished { return Err("remote snapshot did not finish; no local files were changed".into()); }
    idle()?;
    let shared = root.join("worktrees").join(id).join("opencode");
    let mut snapshot = String::new();
    open_export(&shared, "return-snapshot")?.take(41).read_to_string(&mut snapshot)?;
    check_hash(&snapshot)?;
    let mut bundle = OpenOptions::new().write(true).create_new(true).mode(0o600).open(temporary.0.join("repo.bundle"))?;
    let size = std::io::copy(&mut open_export(&shared, "return.bundle")?.take(2 * 1024 * 1024 * 1024 + 1), &mut bundle)?;
    if size > 2 * 1024 * 1024 * 1024 { return Err("return bundle exceeds 2 GiB".into()); }
    let metadata = fs::read(root.join("checkpoints").join(id).join(checkpoint).join("metadata.json"))?;
    let metadata = output("jq", &["--arg", "snapshot", &snapshot, ".returnedSnapshot = $snapshot"], Some(&metadata))?;
    private_file(&temporary.0.join("metadata.json"), &metadata)?;
    let session = http(&address, &password, &format!("/api/experimental/session/{session}/export"), None)?;
    let session = output("jq", &[".data"], Some(&session))?;
    private_file(&temporary.0.join("session.json"), &session)?;
    let status = Command::new("tar").args(["-C", string(&temporary.0)?, "-cf", "-", "metadata.json", "session.json", "repo.bundle"])
        .stdin(Stdio::null()).stdout(Stdio::inherit()).status()?;
    if !status.success() { return Err("could not send return archive".into()); }
    Ok(())
}

fn pull(configuration: &[u8], id: &str) -> Result<()> {
    check_hash(id)?;
    let directory = PathBuf::from(text("git", &["rev-parse", "--show-toplevel"], None)?);
    let origin = repository(&git(&directory, &["remote", "get-url", "origin"], None)?)?;
    let temporary = Temporary::new(&env::temp_dir())?;
    let archive = temporary.0.join("packet.tar");
    let destination = OpenOptions::new().write(true).create_new(true).mode(0o600).open(&archive)?;
    let host = jq(configuration, ".host | select(test(\"^[a-zA-Z0-9_.@-]+$\") and (startswith(\"-\") | not))")?;
    let result = Command::new("ssh").args(["-o", "BatchMode=yes", "-o", "ConnectTimeout=10", &host,
        "/run/current-system/sw/bin/opencode-remote", "host", "export", id])
        .stdin(Stdio::null()).stdout(destination).stderr(Stdio::piped()).output()?;
    if !result.status.success() { return Err(String::from_utf8_lossy(&result.stderr).into_owned().into()); }
    extract(&archive, &temporary.0)?;
    let metadata = fs::read(temporary.0.join("metadata.json"))?;
    if jq(&metadata, ".repository")? != origin || jq(&metadata, ".id")? != id {
        return Err("return belongs to another repository or sandbox".into());
    }
    let snapshot = jq(&metadata, ".returnedSnapshot")?;
    check_hash(&snapshot)?;
    let reference = format!("refs/opencode-remote/returned/{id}/{snapshot}");
    git(&directory, &["fetch", "--no-tags", string(&temporary.0.join("repo.bundle"))?, &format!("refs/opencode-remote/return:{reference}")], None)?;
    if git(&directory, &["rev-parse", &reference], None)? != snapshot { return Err("return snapshot mismatch".into()); }
    let state = env::var_os("XDG_STATE_HOME").map(PathBuf::from)
        .unwrap_or_else(|| PathBuf::from(env::var_os("HOME").unwrap()).join(".local/state"))
        .join("opencode-remote/returns").join(id);
    private_directory(&state)?;
    let session = fs::read(temporary.0.join("session.json"))?;
    let path = state.join(format!("{snapshot}-{}.json", hash(&session)?));
    if !path.exists() { private_file(&path, &session)?; }
    println!("Remote work fetched without changing your checkout or index.\nReview: git diff HEAD {reference}\nConversation export: {}", path.display());
    Ok(())
}

fn http(address: &str, password: &str, path: &str, body: Option<&Path>) -> Result<Vec<u8>> {
    if password.bytes().any(|byte| byte == b'"' || byte == b'\\' || byte.is_ascii_control()) {
        return Err("invalid sandbox password".into());
    }
    let mut configuration = format!("user = \"opencode:{password}\"\nurl = \"http://{address}:4096{path}\"\n");
    if let Some(body) = body {
        configuration.push_str(&format!("header = \"Content-Type: application/json\"\ndata-binary = \"@{}\"\n", body.display()));
    }
    output("curl", &["--silent", "--show-error", "--fail", "--max-time", if path == "/api/info" { "2" } else { "30" }, "--config", "-"], Some(configuration.as_bytes()))
}

fn guest_address(slot: u64) -> String { format!("10.101.{slot}.2") }

fn start(root: &Path, slots: u64, id: &str) -> Result<Vec<u8>> {
    check_hash(id)?;
    let worktree = root.join("worktrees").join(id);
    private_directory(&worktree)?;
    let activated = worktree.join("checkpoint");
    if !activated.exists() {
        let checkpoint = fs::read_to_string(root.join("checkpoints").join(id).join("latest"))?;
        check_hash(&checkpoint)?;
        private_file(&activated, checkpoint.as_bytes())?;
    }
    let checkpoint = fs::read_to_string(&activated)?;
    check_hash(&checkpoint)?;
    let standby = root.join("checkpoints").join(id).join(&checkpoint);
    let mut chosen = None;
    for slot in 1..=slots {
        if fs::read_to_string(root.join("slots").join(slot.to_string()).join("id")).ok().as_deref() == Some(id) {
            chosen = Some(slot);
            if active(slot) { break; }
        }
    }
    let slot = chosen.or_else(|| (1..=slots).find(|slot| !active(*slot))).ok_or("all VM slots are running; stop one before continuing another worktree")?;
    let slot_directory = root.join("slots").join(slot.to_string());
    private_directory(&slot_directory)?;
    if !active(slot) {
        // virtiofsd caches its source directory. Stop it before changing links,
        // even if the hypervisor has already exited.
        stop_slot(slot)?;
        for name in ["workspace", "opencode"] { private_directory(&worktree.join(name))?; }
        // The authoritative copy is outside every guest share. Reading a
        // guest-writable password path would let a guest replace it with a
        // symlink to a host API key and receive that key as HTTP Basic auth.
        let password_path = worktree.join("password");
        if !password_path.exists() {
            let mut bytes = [0; 32];
            File::open("/dev/urandom")?.read_exact(&mut bytes)?;
            let password: String = bytes.iter().map(|byte| format!("{byte:02x}")).collect();
            private_file(&password_path, password.as_bytes())?;
            private_file(&worktree.join("opencode/password"), password.as_bytes())?;
        }
        for (name, source) in [
            ("workspace", worktree.join("workspace")),
            ("opencode", worktree.join("opencode")),
            ("checkpoint", standby.clone()),
            ("repository", root.join("repositories").join(id)),
            ("store.img", worktree.join("store.img")),
            ("nix-var.img", worktree.join("nix-var.img")),
        ] {
            let destination = slot_directory.join(name);
            if fs::symlink_metadata(&destination).is_ok() {
                if destination.is_symlink() { fs::remove_file(&destination)?; }
                // microvm.nix's tmpfiles create empty mount sources on boot.
                // remove_dir refuses anything containing work, unlike rm -rf.
                else if destination.is_dir() { fs::remove_dir(&destination)?; }
                else { return Err(format!("refusing to replace {}", destination.display()).into()); }
            }
            symlink(source, destination)?;
        }
        let assignment = slot_directory.join("id");
        if assignment.exists() { fs::remove_file(&assignment)?; }
        private_file(&assignment, id.as_bytes())?;
        output("systemctl", &["start", &format!("microvm@opencode-{slot}.service")], None)?;
    }
    let address = guest_address(slot);
    let password = fs::read_to_string(worktree.join("password"))?;
    let mut healthy = false;
    for _ in 0..90 {
        if http(&address, &password, "/api/info", None).is_ok() { healthy = true; break; }
        thread::sleep(Duration::from_secs(1));
    }
    if !healthy { return Err("VM started, but OpenCode did not become healthy; its workspace is retained".into()); }
    let record = worktree.join("session");
    let session = if record.exists() { fs::read_to_string(record)? } else {
        let transfer = fs::read(standby.join("session.json"))?;
        let temporary = Temporary::new(&root.join("incoming"))?;
        let body = temporary.0.join("import.json");
        let response = if transfer == b"null\n" {
            private_file(&body, b"{\"location\":{\"directory\":\"/workspace\"}}")?;
            http(&address, &password, "/api/session", Some(&body))?
        } else {
            let session = format!("ses_{}", hash(format!("{id}:{checkpoint}").as_bytes())?);
            let bytes = output("jq", &["--arg", "id", &session,
                ".info.id = $id | del(.info.parentID, .info.fork, .info.permissions, .info.revert) | .info.agent = \"build\" | (if .info.model.providerID == \"foundry\" then .info.model.providerID = \"anthropic\" elif (.info.model.providerID == \"anthropic\" or .info.model.providerID == \"openai\") then . else del(.info.model) end) | .info.location = {directory:\"/workspace\"} | .location = {directory:\"/workspace\"}"], Some(&transfer))?;
            private_file(&body, &bytes)?;
            // A stable import ID makes retry after a client disconnect safe.
            match http(&address, &password, &format!("/api/session/{session}"), None) {
                Ok(response) => response,
                Err(_) => http(&address, &password, "/api/experimental/session/import", Some(&body))?,
            }
        };
        let session = jq(&response, ".data.id")?;
        check_session(&session)?;
        private_file(&record, session.as_bytes())?;
        session
    };
    json(&["--arg", "address", &address, "--arg", "password", &password,
        "--arg", "session", &session, "--arg", "checkpoint", &checkpoint,
        "{address:$address,password:$password,session:$session,checkpoint:$checkpoint}"])
}

fn host(arguments: &[String]) -> Result<()> {
    let configuration = host_configuration()?;
    let root = PathBuf::from(jq(&configuration, ".stateDirectory")?);
    let slots: u64 = jq(&configuration, ".slots")?.parse()?;
    let _lock = lock(&root)?;
    match arguments.iter().map(String::as_str).collect::<Vec<_>>().as_slice() {
        ["receive", id, checkpoint] => receive(&root, id, checkpoint, std::io::stdin().lock()),
        ["start", id] => { std::io::stdout().write_all(&start(&root, slots, id)?)?; Ok(()) },
        ["export", id] => export(&root, slots, id),
        ["stop", id] => {
            check_hash(id)?;
            for slot in 1..=slots {
                if fs::read_to_string(root.join("slots").join(slot.to_string()).join("id")).ok().as_deref() == Some(*id) { stop_slot(slot)?; }
            }
            Ok(())
        },
        ["list"] => {
            let directory = root.join("checkpoints");
            if !directory.exists() { return Ok(()); }
            for entry in fs::read_dir(directory)? {
                let entry = entry?;
                let id = entry.file_name().to_string_lossy().into_owned();
                if !valid_hash(&id) { continue; }
                let latest = fs::read_to_string(entry.path().join("latest"))?;
                check_hash(&latest)?;
                let metadata = fs::read(entry.path().join(latest).join("metadata.json"))?;
                let running = (1..=slots).any(|slot| active(slot) && fs::read_to_string(root.join("slots").join(slot.to_string()).join("id")).ok().as_deref() == Some(&id));
                println!("{id}\t{}\t{}\t{}", if running { "running" } else { "standby" }, jq(&metadata, ".repository")?, jq(&metadata, ".branch")?);
            }
            Ok(())
        },
        _ => Err("unknown sandbox host operation".into()),
    }
}

struct Tunnel(Child);
impl Drop for Tunnel {
    fn drop(&mut self) { let _ = self.0.kill(); let _ = self.0.wait(); }
}

fn connect(configuration: &[u8], id: &str) -> Result<()> {
    check_hash(id)?;
    let response = remote(configuration, &["start", id], None)?;
    let address = jq(&response, ".address")?;
    let password = jq(&response, ".password")?;
    let session = jq(&response, ".session")?;
    let host = jq(configuration, ".host")?;
    let listener = TcpListener::bind("127.0.0.1:0")?;
    let port = listener.local_addr()?.port();
    drop(listener);
    let mut tunnel = Tunnel(Command::new("ssh").args(["-N", "-o", "BatchMode=yes", "-o", "ExitOnForwardFailure=yes",
        "-o", "ServerAliveInterval=30", "-L", &format!("127.0.0.1:{port}:{address}:4096"), &host])
        .stdin(Stdio::null()).stdout(Stdio::null()).spawn()?);
    let mut ready = false;
    for _ in 0..100 {
        if tunnel.0.try_wait()?.is_some() { return Err("SSH tunnel exited".into()); }
        if TcpStream::connect(("127.0.0.1", port)).is_ok() { ready = true; break; }
        thread::sleep(Duration::from_millis(100));
    }
    if !ready { return Err("SSH tunnel did not become ready".into()); }
    let status = Command::new("opencode").args(["--server", &format!("http://127.0.0.1:{port}"), "--session", &session, "/workspace"])
        .env("OPENCODE_PASSWORD", password).status()?;
    if !status.success() { return Err("OpenCode client exited unsuccessfully; the remote VM is still running".into()); }
    Ok(())
}

fn main_result() -> Result<()> {
    let arguments: Vec<String> = env::args().skip(1).collect();
    if arguments.first().map(String::as_str) == Some("host") { return host(&arguments[1..]); }
    let configuration = config()?;
    match arguments.iter().map(String::as_str).collect::<Vec<_>>().as_slice() {
        ["push"] => push(&configuration, None, false),
        ["push", "--session", session] => push(&configuration, Some(session), false),
        ["push", "--automatic", "--session", session] => push(&configuration, Some(session), true),
        ["connect", id] => connect(&configuration, id),
        ["pull", id] => pull(&configuration, id),
        ["list"] => { std::io::stdout().write_all(&remote(&configuration, &["list"], None)?)?; Ok(()) },
        ["stop", id] => { check_hash(id)?; remote(&configuration, &["stop", id], None)?; Ok(()) },
        _ => Err("usage: wt sandbox push [--session ID] | connect ID | pull ID | list | stop ID".into()),
    }
}

fn main() {
    if let Err(error) = main_result() { eprintln!("opencode-remote: {error}"); std::process::exit(1); }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::os::unix::fs::PermissionsExt;

    fn fixture() -> Temporary {
        let temporary = Temporary::new(&env::temp_dir()).unwrap();
        git(&temporary.0, &["init", "--initial-branch=main"], None).unwrap();
        git(&temporary.0, &["config", "user.name", "Sandbox Test"], None).unwrap();
        git(&temporary.0, &["config", "user.email", "sandbox@example.invalid"], None).unwrap();
        git(&temporary.0, &["config", "commit.gpgsign", "false"], None).unwrap();
        fs::write(temporary.0.join("tracked"), b"base\n").unwrap();
        fs::write(temporary.0.join("deleted"), b"remove me\n").unwrap();
        fs::write(temporary.0.join(".gitignore"), b"ignored\n").unwrap();
        git(&temporary.0, &["add", "."], None).unwrap();
        git(&temporary.0, &["commit", "-m", "base"], None).unwrap();
        temporary
    }

    #[test]
    fn origins_do_not_carry_credentials() {
        assert_eq!(repository("git@github.com:jrolfs/system.git").unwrap(), "github.com/jrolfs/system");
        assert_eq!(repository("https://secret@github.com/jrolfs/system.git").unwrap(), "github.com/jrolfs/system");
        assert_eq!(repository("ssh://git@github.com/jrolfs/system.git").unwrap(), "github.com/jrolfs/system");
        assert!(repository("/Users/jamie/project").is_err());
        assert!(repository("https://github.com/jrolfs/system?token=secret").is_err());
    }

    #[test]
    fn ids_cannot_be_paths_or_shell_commands() {
        assert!(valid_hash(&"a".repeat(40)));
        for id in ["../workspace", "--help", "abc;id", "", &"A".repeat(40)] { assert!(!valid_hash(id)); }
        assert!(check_session("ses_test0123").is_ok());
        assert!(check_session("ses_test;id").is_err());
    }

    #[test]
    fn private_transfers_are_cleaned_up() {
        let temporary = Temporary::new(&env::temp_dir()).unwrap();
        let path = temporary.0.clone();
        assert_eq!(fs::metadata(&path).unwrap().permissions().mode() & 0o777, 0o700);
        private_file(&path.join("secret"), b"private").unwrap();
        assert!(private_file(&path.join("secret"), b"replace").is_err());
        assert_eq!(fs::metadata(path.join("secret")).unwrap().permissions().mode() & 0o777, 0o600);
        drop(temporary);
        assert!(!path.exists());
    }

    #[test]
    fn output_drains_large_pipes() {
        let bytes = vec![b'a'; 1024 * 1024];
        assert_eq!(output("cat", &[], Some(&bytes)).unwrap(), bytes);
    }

    #[test]
    fn guest_exports_cannot_follow_symlinks_or_block_on_fifos() {
        let temporary = Temporary::new(&env::temp_dir()).unwrap();
        private_file(&temporary.0.join("regular"), b"work").unwrap();
        assert!(open_export(&temporary.0, "regular").is_ok());
        symlink(temporary.0.join("regular"), temporary.0.join("link")).unwrap();
        assert!(open_export(&temporary.0, "link").is_err());
        private_directory(&temporary.0.join("directory")).unwrap();
        assert!(open_export(&temporary.0, "directory").is_err());
        output("mkfifo", &[string(&temporary.0.join("fifo")).unwrap()], None).unwrap();
        assert!(open_export(&temporary.0, "fifo").is_err());
    }

    #[test]
    fn checkpoint_preserves_the_index_and_recreates_dirty_files() {
        let source = fixture();
        fs::write(source.0.join("tracked"), b"staged\n").unwrap();
        git(&source.0, &["add", "tracked"], None).unwrap();
        fs::write(source.0.join("tracked"), b"unstaged\n").unwrap();
        fs::remove_file(source.0.join("deleted")).unwrap();
        fs::write(source.0.join("untracked"), b"new\n").unwrap();
        fs::write(source.0.join("ignored"), b"never upload\n").unwrap();
        let before = fs::read(source.0.join(".git/index")).unwrap();
        let head = git(&source.0, &["rev-parse", "HEAD"], None).unwrap();
        let temporary = Temporary::new(&env::temp_dir()).unwrap();
        let snapshot = bundle(&source.0, &temporary.0, &"a".repeat(40), "main", &head, "test").unwrap();
        assert_eq!(before, fs::read(source.0.join(".git/index")).unwrap());
        assert_eq!(git(&source.0, &["show", &format!("{snapshot}:tracked")], None).unwrap(), "unstaged");
        assert_eq!(git(&source.0, &["show", &format!("{snapshot}:untracked")], None).unwrap(), "new");
        assert!(git(&source.0, &["show", &format!("{snapshot}:ignored")], None).is_err());
        assert!(git(&source.0, &["show", &format!("{snapshot}:deleted")], None).is_err());
        assert_eq!(git(&source.0, &["rev-parse", &format!("{snapshot}^")], None).unwrap(), head);

        let recipient = fixture();
        git(&recipient.0, &["fetch", string(&temporary.0.join("repo.bundle")).unwrap(), &format!("refs/opencode-remote/{}", "a".repeat(40))], None).unwrap();
        git(&recipient.0, &["checkout", "--detach", &head], None).unwrap();
        git(&recipient.0, &["restore", "--source", &snapshot, "--worktree", "--", ":/"], None).unwrap();
        assert_eq!(fs::read(recipient.0.join("tracked")).unwrap(), b"unstaged\n");
        assert_eq!(fs::read(recipient.0.join("untracked")).unwrap(), b"new\n");
        assert!(!recipient.0.join("deleted").exists());
        assert!(!recipient.0.join("ignored").exists());
        assert_eq!(git(&recipient.0, &["rev-parse", "HEAD"], None).unwrap(), head);
    }

    #[test]
    fn identical_work_deduplicates_and_a_rejected_packet_does_not_change_latest() {
        let source = fixture();
        let head = git(&source.0, &["rev-parse", "HEAD"], None).unwrap();
        let first = Temporary::new(&env::temp_dir()).unwrap();
        let second = Temporary::new(&env::temp_dir()).unwrap();
        let id = "a".repeat(40);
        assert_eq!(bundle(&source.0, &first.0, &id, "main", &head, "test").unwrap(), bundle(&source.0, &second.0, &id, "main", &head, "test").unwrap());

        let host = Temporary::new(&env::temp_dir()).unwrap();
        let checkpoint = "b".repeat(40);
        assert!(receive(&host.0, &id, &checkpoint, &b"not a tar archive"[..]).is_err());
        assert!(!host.0.join("checkpoints").exists());
    }

    #[test]
    fn receiving_changes_standby_only_and_rejects_invalid_metadata() {
        let source = fixture();
        let head = git(&source.0, &["rev-parse", "HEAD"], None).unwrap();
        let transfer = Temporary::new(&env::temp_dir()).unwrap();
        let host = Temporary::new(&env::temp_dir()).unwrap();
        let id = "a".repeat(40);
        let snapshot = bundle(&source.0, &transfer.0, &id, "main", &head, "test").unwrap();
        private_file(&transfer.0.join("session.json"), b"null\n").unwrap();
        let session_hash = hash(b"null\n").unwrap();
        let metadata = json(&["--arg", "id", &id, "--arg", "head", &head, "--arg", "snapshot", &snapshot,
            "--arg", "sessionHash", &session_hash,
            "{version:1,id:$id,repository:\"example.invalid/project\",branch:\"main\",head:$head,snapshot:$snapshot,sessionHash:$sessionHash}"]).unwrap();
        private_file(&transfer.0.join("metadata.json"), &metadata).unwrap();
        let checkpoint = hash(&metadata).unwrap();
        let archive = transfer.0.join("packet.tar");
        output("tar", &["-C", string(&transfer.0).unwrap(), "-cf", string(&archive).unwrap(), "metadata.json", "session.json", "repo.bundle"], None).unwrap();
        let active = host.0.join("worktrees").join(&id).join("workspace");
        private_directory(&active).unwrap();
        private_file(&active.join("remote-work"), b"do not overwrite").unwrap();
        receive(&host.0, &id, &checkpoint, File::open(&archive).unwrap()).unwrap();
        let latest = host.0.join("checkpoints").join(&id).join("latest");
        assert_eq!(fs::read_to_string(&latest).unwrap(), checkpoint);
        assert!(!host.0.join("checkpoints").join(&id).join(&checkpoint).join("repo.bundle").exists());
        let repository = host.0.join("repositories").join(&id);
        let objects = git(&repository, &["count-objects", "-v"], None).unwrap();
        let next_metadata = output("jq", &[". + {sourceHost:\"second-upload\"}"], Some(&metadata)).unwrap();
        fs::write(transfer.0.join("metadata.json"), &next_metadata).unwrap();
        output("tar", &["-C", string(&transfer.0).unwrap(), "-cf", string(&archive).unwrap(), "metadata.json", "session.json", "repo.bundle"], None).unwrap();
        let next = hash(&next_metadata).unwrap();
        receive(&host.0, &id, &next, File::open(&archive).unwrap()).unwrap();
        assert_eq!(objects, git(&repository, &["count-objects", "-v"], None).unwrap());
        let recipient = fixture();
        git(&recipient.0, &["fetch", "--no-tags", string(&repository).unwrap(), &format!("{snapshot}:refs/opencode-remote/source")], None).unwrap();
        assert_eq!(git(&recipient.0, &["rev-parse", "refs/opencode-remote/source"], None).unwrap(), snapshot);
        assert_eq!(fs::read(active.join("remote-work")).unwrap(), b"do not overwrite");
        assert!(!host.0.join("slots").exists());
        assert!(receive(&host.0, &id, &"b".repeat(40), File::open(&archive).unwrap()).is_err());
        assert_eq!(fs::read_to_string(&latest).unwrap(), next);
    }
}
