# TimeMachineStatus fork development

The fork adds backup alerts, guided setup, the automatic-backups card, and support for a private Sparkle feed. The alerts, setup, and card are pending the author's decision. [LICENSE.md](../LICENSE.md) requires the author's express permission to copy or distribute TimeMachineStatus.

## Branches and upstream

- `main` tracks the upstream baseline. `upstream` is the author's repository and `origin` is the fork.
- `feat/backup-notifications` carries the notification changes. `feat/setup-and-turn-on` builds on it with setup, the card, and the polling and settings-read changes. Use feature branches for upstream pull requests and discuss new features with the author first. [Upstream contribution notes](../README.md#contributing)
- `fork/local` combines the feature branches and private feed support. Use it for local builds. Keep the feed commit and private configuration out of upstream pull requests.

To pull in upstream changes, fetch first and review the upstream branch before updating the baseline. From a clean checkout, the fast-forward command stops if the baseline has diverged.

```sh
git fetch upstream
git log --oneline main..upstream/main
git switch main
git merge --ff-only upstream/main
```

Bring the updated baseline into the feature branches in dependency order, then merge the reviewed changes into `fork/local` and rebuild. Review conflicts in polling, setup, and the Sparkle plist before merging. Keep the fork's build-time feed override on `fork/local`.

## App flow and source map

| Source | Responsibility |
| --- | --- |
| [AppDelegate.swift](../TimeMachineStatus/AppDelegate.swift), [TimeMachineStatusApp.swift](../TimeMachineStatus/TimeMachineStatusApp.swift) | Wire the menu bar item, settings, setup window, Sparkle updater, and notification delegate. The app scene decides whether to open setup automatically. |
| [TMUtility.swift](../TimeMachineStatus/ViewModel/TMUtility.swift), [Preferences.swift](../TimeMachineStatus/Model/Preferences/Preferences.swift), [Constants.swift](../Shared/Constants.swift) | Read Time Machine status and settings, decode the plist, and run the existing start, stop, and browse commands. Polling feeds the alert provider. |
| [BackupAlert.swift](../TimeMachineStatus/Model/BackupAlert.swift), [NotificationProvider.swift](../TimeMachineStatus/ViewModel/NotificationProvider.swift) | Evaluate conditions, persist observation and delivery history, request macOS notification permission, and handle notification clicks. |
| [StatusSample.swift](../TimeMachineStatus/Model/BackupState/StatusSample.swift), [BackupActivityMonitor.swift](../TimeMachineStatus/Model/BackupActivityMonitor.swift) | Parse each `tmutil status` reading tolerantly and decide whether a backup is stuck, can't reach its disk, or won't fit. |
| [SetupStep.swift](../TimeMachineStatus/Model/SetupStep.swift), [InitializeView.swift](../TimeMachineStatus/Views/InitializeView.swift), [SettingsView.swift](../TimeMachineStatus/Views/SettingsView.swift) | Calculate incomplete steps, record skips, and provide the setup and preferences controls. |
| [LaunchItemProvider.swift](../TimeMachineStatus/ViewModel/LaunchItemProvider.swift), [HelperAppDelegate.swift](../TimeMachineStatusHelper/HelperAppDelegate.swift) | Register or unregister the bundled login helper through `SMAppService`. The helper opens the main app if it isn't already running. |
| [MenuView.swift](../TimeMachineStatus/Views/MenuView.swift), [UserfacingError.swift](../TimeMachineStatus/Error/UserfacingError.swift), [UserfacingErrorView.swift](../TimeMachineStatus/Components/UserfacingErrorView.swift) | Present read errors and the automatic-backups card. The card opens Time Machine settings for the user to make the change. |

### Reading Time Machine settings

`TMUtilityImpl` runs `/usr/bin/tmutil status` on a one-shot timer, rescheduled after the status read. The normal delay is 2 seconds while running and 15 seconds while idle. It attempts a settings read on the first poll, on a forced refresh, when it observes a transition from running to idle, or on a poll at least 60 seconds after the previous read attempt. Opening the popover and successfully issuing a start or stop command request a forced refresh. Command reads run off the main actor with a five-second kill timer.

1. The primary read runs `/usr/bin/defaults export /Library/Preferences/com.apple.TimeMachine -` and decodes its property-list output.
2. If export or decoding fails, the app reads and decodes `/Library/Preferences/com.apple.TimeMachine.plist` directly. The failure logs identify the source and error code without logging plist contents.
3. A successful read sets `canReadPreferences` and updates `lastUpdated`. If both attempts fail, the app retains the previous decoded data and timestamp, marks settings unreadable, and sets a user-facing error. A final file-read permission error gets the permission-specific card.
4. [PreferencesFileImporterViewModifier.swift](../TimeMachineStatus/Components/PreferencesFileImporterViewModifier.swift) offers a plist picker that accepts the expected filename. The selection triggers a forced refresh through the same two readers. The selected URL isn't used as a separate data source and the app doesn't store a bookmark.

`AutoBackup` accepts a Boolean or integer and is optional. Only explicit false enables the Turn On card. The card's copy depends on whether there is a destination. Its button opens Time Machine settings. The card uses the last decoded preferences, so a subsequent read failure can leave the previous card visible alongside the error.

### Alerts and the ledger

Alerts are opt-in through `notificationsEnabled` (default false). The provider polls macOS notification settings and can post when authorization is granted, alerts are enabled, and the style is Banner or Alert. The in-app switch and macOS permission are separate. The app asks for alert and sound authorization only when the system status is undetermined.

| Alert | Evaluation | Hold and repeat |
| --- | --- | --- |
| Backup failed | Per destination, the maximum attempt date is later than the maximum snapshot date, or there is an attempt with no snapshot. This rule uses dates rather than the result code. | No hold. At most once per attempt. A later attempt is subject to a 24-hour cooldown per destination. An observed success newer than the notified attempt clears the cooldown and retains the sent attempt date. |
| Time Machine is off | `AutoBackup == false`. Missing values do not count as false. | 10-minute hold, then every 24 hours while active. |
| No recent backup | Across all destinations, no snapshot exists or the newest snapshot is strictly older than `notificationsOverdueDays` (1, 3, or 7 days, default 1). Requires no running backup and automatic backups not explicitly disabled. | 10-minute hold, then every 24 hours while active. |
| Can't check your backups | Settings are unreadable, have no successful read timestamp, or were last read over 60 minutes ago. This evaluation returns only this alert. | 10-minute hold, then every 24 hours while active. |
| Backup disk almost full | Per destination, available bytes are strictly less than `max(0.05 * capacity, 10_000_000_000)`. Capacity is quota in decimal GB when present, otherwise used plus available bytes. Skip missing free space or unknown or nonpositive capacity. | No hold, then every 7 days per destination while active. |
| Backup seems stuck | A running phase shows no progress for its threshold of observed time: Copying 60 min (3 h without counters), Finding Changes 90 min with frozen counters (3 h without counters), Preparing, Mounting, Finishing and Stopping 60 min, thinning 3 h, an unknown phase 6 h. Thresholds double when the destination has no backup yet. Clears on progress, a new phase or the end of the backup. | No hold. Every 24 hours, with a 24-hour cooldown that survives resolution. |
| Can't reach backup disk | Time Machine stays in Starting, Finding Backup Volume or Mounting Backup Volume for 15 min of observed time, or at least 2 sessions end without reaching the disk, the first and last at least 60 min apart. Only Mounting Disk Image, Finding Changes, Copying, Finishing and thinning count as reaching it; Preparing and Stopping don't, because they also happen when Time Machine gives up. Lasts until a session reaches the disk or a newer snapshot appears. | No hold. Every 24 hours per destination, with a cooldown that survives resolution. |
| Backup won't fit | While Copying, with settings read after the copy started: the remaining bytes exceed `BytesAvailable + 1 GB`, and the disk has at most 1 backup or the remaining bytes exceed half its capacity. The condition must hold on samples 120 s apart. Stays until a later copy fits or a newer snapshot appears. | No hold. Every 24 hours per destination, with a cooldown that survives resolution. |

When a backup is running, failure and low-space checks skip its destination, or all destinations if the active ID is unknown. The ledger preserves observations suppressed by a running backup and avoids resolving other alerts when settings are unreadable. A check with readable settings removes resolved observations and the corresponding delivered notifications. The provider stores a JSON ledger in app defaults under `notificationLedger` and stamps delivery after the notification center accepts the request. Clicking **Can't check your backups** tries to open the app's settings. The other notifications open Time Machine in System Settings.

### Backup activity monitor

`BackupActivityMonitor` is a pure value type fed by `NotificationProviderImpl` after each poll with the parsed status sample, the settings and their read time. It never probes, mounts or contacts a destination, and it adds no process or network activity: it reads only the `tmutil status` output and settings the app already polls. A phase is identified by its name, destination ID and `DateOfStateChange`; a change resets its clock. Only gaps of 300 s or less between samples count, so sleep, suspension and failed reads don't. A failed status read leaves the state unchanged. The state lives in memory, so a relaunch starts the clocks again and may resolve an alert until the evidence builds again; the ledger's persisted cooldown prevents repeat alerts. A sample without a destination ID is attributed to `LastDestinationID`, then to the only configured destination. In Debug builds, `TMS_ALERT_TIME_SCALE=60` divides the time thresholds by 60 for manual testing.

### Setup rules

- After the first settings-read attempt completes, the app refreshes notification and login-item status. Access is incomplete if settings are unreadable. Alerts are incomplete unless the in-app switch and macOS presentation are both available. Login is incomplete unless `SMAppService` reports the helper enabled.
- The window opens on launch if any incomplete step hasn't been skipped. The access row appears only after a failed read. The first visible incomplete step gets the primary button. If the login item requires approval, setup opens macOS Login Items.
- **Skip for Now** saves the incomplete steps in `setupSkippedSteps`. Skips are pruned when their steps become complete. Turning off alerts or disabling the login item in General settings records the corresponding skip.
- **Set Up…** opens the window from the menu regardless of skips. The launch-opened window closes about a second after all steps are complete. A manually opened window stays open for **Done**.

## Build and test

Use Xcode with a macOS 15 or newer SDK. The main app deployment target is macOS 15. Open `TimeMachineStatus.xcodeproj`, select the **TimeMachineStatus** scheme, and use **Run** for a local launch. For a signed run, use your own signing team on both the app and helper targets. From the checkout, build and syntax-check the feed scripts with the following commands.

```sh
xcodebuild build -project TimeMachineStatus.xcodeproj -scheme TimeMachineStatus \
  -configuration Debug -destination 'generic/platform=macOS' \
  -derivedDataPath DerivedData CODE_SIGNING_ALLOWED=NO
bash -n scripts/release-private.sh
bash -n scripts/install-feed-server.sh
xcodebuild test -project TimeMachineStatus.xcodeproj -scheme TimeMachineStatus \
  -destination 'platform=macOS' -derivedDataPath DerivedData CODE_SIGNING_ALLOWED=NO
```

`TimeMachineStatusTests` is a non-hosted Swift Testing target. It compiles the alert, monitor, status and settings sources directly, so tests don't launch the menu bar app, and uses scrubbed fixtures in `TimeMachineStatusTests/Fixtures`. It covers the status parser, the new alert rules, the ledger and the new strings. Setup, preference fallback and command handling were checked with out-of-tree harnesses. For manual checks, use a signed app for macOS permissions and verify these paths.

- Exercise setup with readable and unreadable settings. Check picker selection, notification permission and denial, refusal to present banners when the alert style is disabled, and **Skip for Now** followed by manual reopening.
- Check below, at, and above the alert thresholds with controlled data. Exercise active-destination suppression, failure deduplication across restart, cooldown reset after success, and verify that shrinking history alone does not generate an alert.
- In a signed build, test actual sign-out/sign-in for the helper, VoiceOver through all setup states, and an update from a lower private build through Sparkle. Treat screenshots, a successful archive, and a readable appcast as separate checks from those outcomes.

## Private Sparkle feed

[Info.plist](../TimeMachineStatus/Info.plist) takes `SUFeedURL` from the `TMS_FEED_URL` build setting and contains the fork's Sparkle public key. The private release script uses the matching private key in the Sparkle tools' `tms-fork` account. The upstream cask uses the official release and its own feed.

Both scripts read a local property list named `config` in the user's Library under `Application Support/TMSFork`. Keep this file, signing material, and release output outside Git. The scripts read these keys.

| Key | Value |
| --- | --- |
| `feedURL` | HTTPS appcast URL ending in `/appcast.xml`. The same URL is embedded in the app. |
| `feedDirectory` | Absolute path of the served feed directory. |
| `releaseDirectory` | Absolute path for archives, exports, DerivedData, and staged feed files. |
| `sparkleDirectory` | Absolute path to the Sparkle tools directory containing `bin/generate_appcast`. |
| `signingIdentity` | Developer ID signing identity for archive and export. |
| `developmentTeam` | Signing team ID. |
| `packageCache` | Optional absolute path for cloned Swift packages. With this key set, the archive command disables automatic package resolution. |

On a clean `fork/local`, run [release-private.sh](../scripts/release-private.sh) with a build number, for example `scripts/release-private.sh 30.4` if it is newer than every build in the feed and unused. The marketing version stays at `0.3.0`. The build number is `30.N` for a positive decimal suffix `N`. The script refuses an existing download, a non-increasing build, or an existing archive or export for that build. It locks the feed during publication.

The script archives and exports with Developer ID signing, checks the exported signature and bundle metadata, generates a ZIP and a signed enclosure in the appcast, and checks the enclosure's build, URL, signature field, and byte length. It publishes the ZIP before replacing the appcast. It neither runs notarization nor performs a client update.

[install-feed-server.sh](../scripts/install-feed-server.sh) installs a per-user LaunchAgent to serve the feed directory via Python 3 HTTP on loopback port 8790. A separate private HTTPS endpoint must expose the configured appcast and ZIPs. Running the script with `--uninstall` unloads and removes the LaunchAgent. Feed files remain on disk.

### Rollback

Keep a copy of the last known-good signed app and appcast before publishing. If a bad build is offered, restore the previous appcast alongside its matching ZIPs to stop offering the bad build. The scripts provide no automatic rollback. To recover a Mac that already installed the bad build, quit the app and replace it with the known-good signed copy, or publish the known-good code as a new, higher `30.N` build. Restoring the old appcast alone doesn't downgrade clients.

## Known limitations and unverified paths

- A real Sparkle update through the private feed, login launch after signing in, and VoiceOver remain untested.
- When no backup disk is configured and `AutoBackup` is absent, there is no Turn On card. Explicit false with no disk shows the **Add Backup Disk** instructions.
- The overdue rule uses the newest snapshot anywhere. It does not alert if one disk falls behind while another has a recent backup. The destination view shows a snapshot count, but shrinking backup history is not detected.
- The app reads Time Machine's records, which may lag activity and do not prove that any specific file can be restored. Low space and won't-fit are based on recorded values. Stuck and unreachable rules depend on undocumented `tmutil status` phases; Time Machine's behavior with an unreachable network disk has not been captured, and the Finding Changes fixtures are synthetic.
