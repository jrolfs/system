# MAS reinstalls with Spotlight indexing enabled

Ala's switches attempted to install every configured App Store app despite
the apps already being present. This is not the earlier indexing-disabled
case: `mdutil -s` reports indexing enabled on both `/` and the Data volume,
and `mds` and `mds_stores` are running.

## What is verified

- MAS 7.0.0 returns no installed apps, with exit status zero.
- Each of the six managed bundles has a nonempty `_MASReceipt/receipt`, and
  `mdls -raw -name kMDItemAppStoreAdamID` returns the expected ID.
- A search for application bundles under `/Applications` finds Safari only.
  It lives on the system cryptex rather than the Data volume. A search under
  `/System/Applications` finds 65 application bundles. The same query under
  `/System/Volumes/Data` finds none.
- Repeating the App Store ID query from Hammerspoon's process context also
  returns zero.
- A test import of Fantastical succeeds through Apple's Application importer.
  Submitting actual imports for all six bundles still leaves the App Store
  query empty after one minute. The audit script and its dry-run/apply logs
  are in `audit/ala/spotlight/2026-12-05-reimport-app-store-apps.*`.
- The Data volume is 96% full, with 22 GB available. This is an observation,
  not proof that low disk space is the cause.

## Follow-up: Data-volume index rebuild

Search Privacy was empty. Spotlight's logs show the Data volume was flagged
`lowDiskSpace:1` at 05:44 PST. At 05:54 PST the flag cleared, `mds` opened a
new Data-volume index, and a full scan started. At the follow-up check, the
volume had 39 GB free and `mdsync` was still active. The low-space event is
confirmed, but the logs don't establish what caused the original failure.

Let that scan finish before attempting any reset. [Apple notes that a full
index can take hours or days](https://support.apple.com/en-us/102321). Then
check whether the managed apps appear in both queries:

```sh
mdfind -onlyin /Applications 'kMDItemAppStoreAdamID == *'
MAS_NO_AUTO_INDEX=1 mas list
```

## Safe activation

`modules/darwin/mas-install.sh` keeps `mas list` as its primary source. Before
installing an omitted app it accepts the expected `/Applications/<name>.app`
only when its receipt is nonempty and its ID matches. An existing bundle that
can't be verified is left alone with a warning, rather than overwritten.
Missing bundles still get installed.

The fallback defaults on and can be disabled per host:

```nix
appStore.receiptFallback = false;
```

Build and inspect the installer without activating or installing anything:

```sh
nix build --no-link --print-out-paths \
  .#darwinConfigurations.ala.config.system.build.masInstaller
# Run the printed path's bin/mas-install --check.
```

The enabled check skips all six apps. The disabled check says it would install
all six. The initial validation did not install, upgrade, switch, or reset the
index. The follow-up also verified that Ala's active generation invokes the
fallback-enabled installer and that its `--check` still skips all six apps.
MAS auto-indexing is disabled for the installer's query so repeated switches
don't keep submitting imports that cannot finish before that query returns.

## Updates

Receipt detection is an installation guard, not a version check. Switches still
leave updates to the App Store. Ala's system `com.apple.commerce AutoUpdate`
is currently `0`; this change doesn't turn automatic updates on or off.
Use the App Store's Updates page, or explicitly enable its Automatic Updates
setting if desired.

`mas outdated` and `mas upgrade` also enumerate installed apps through
Spotlight. Passing app IDs to `mas upgrade` still filters that same enumeration
in MAS 7.0.0, so it is not a reliable update workaround while searches are
broken. Don't use `mas install` or `--force` as an update mechanism: that would
reintroduce the reinstall behavior this change avoids.
