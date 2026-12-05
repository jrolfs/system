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

The underlying cause is unresolved. The next check is Spotlight's Data-volume
configuration, especially privacy exclusions. This requires a root read:

```sh
sudo mdutil -P /System/Volumes/Data
```

Also check System Settings → Spotlight → Search Privacy. Don't erase the
whole-volume index before checking exclusions and disk space.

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
all six. No install, upgrade, full switch or index reset was performed while
validating the workaround. MAS auto-indexing is disabled for the installer's
query so repeated switches don't keep submitting imports that cannot finish
before that query returns.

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
