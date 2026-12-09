# TimeMachineStatus user guide

TimeMachineStatus puts your Time Machine backup status in the Mac menu bar. See when and where Time Machine last backed up your Mac, or start or stop a backup from the menu.

## Install the official app

TimeMachineStatus requires macOS 15 or later. If you use Homebrew, open Terminal and run this command.

```sh
brew install --cask timemachinestatus
```

Open TimeMachineStatus from Applications. Look for the clock icon in your menu bar. [Homebrew cask](https://formulae.brew.sh/cask/timemachinestatus)

The official app from Homebrew does not include backup alerts, guided setup, or the **Turn On** card. Those fork features are pending the author's decision.

[LICENSE.md](../LICENSE.md) forbids copying or distributing TimeMachineStatus without the author's express permission.

## Set up the fork

Setup opens if a step still needs your attention. To reopen it, click the clock in the menu bar, then the small app icon at the bottom right of the panel, and choose **Set Up…**. The screenshots show sample data.

![Setup with Backup alerts and Open at login waiting to be turned on](images/setup.png)

- Under **Backup alerts**, click **Turn On** and allow notifications when macOS asks. If macOS has notifications turned off for the app, click **Open Notification Settings** and choose **Banners** or **Alerts** for TimeMachineStatus.
- Under **Open at login**, click **Turn On** to have the app open when you sign in. If you see **Open Login Items**, click it and enable TimeMachineStatus in macOS.
- If you see **Read Time Machine settings**, click **Grant Access**. Select `com.apple.TimeMachine.plist`, then click **Select**. If you need to find it, press Command-Shift-G in the file chooser and enter `/Library/Preferences`. The app tries reading the settings again after you select the file.

![Setup with the Grant Access button for the Time Machine settings file](images/setup-access.png)

Choose **Skip for Now** to come back to unfinished steps later. The setup window closes on its own when you finish the steps at launch. If you opened it from the menu, click **Done**.

## Read the menu bar and backup panel

The menu bar icon changes while Time Machine is working and can show the current phase and percent complete. An exclamation mark can appear when the app sees a failed backup. Click the icon for details.

- **Destinations** lists the disks Time Machine uses. A row can show the last backup to that disk, used and free space, live progress, and a red warning triangle for a failed backup. Hover over the triangle for the error and click it to open Time Machine settings. Use the play or stop button on the row to start a backup to that disk or stop the one already running. While a backup is running, the other disks can't start another one from the panel.
- Click a destination or Control-click it and choose **Show Info**. The details can include encryption, network address, file system, used and free space, quota, backup count, last successful backup, last attempt, and an error with its code. The same menu offers **Backup to** the named disk or **Cancel Backup**, depending on what the disk is doing.
- **General Info** expands to show the disk image name, whether automatic backups are enabled, the backup interval and power requirement when available, and the excluded paths the app can read.
- The play or stop button at the bottom starts or stops a Time Machine backup without choosing a disk. Beside it you may see live progress or the last backup and an estimate for the next one. That estimate comes from the last backup time plus the saved interval. If the estimate is already in the past, the panel says **Last automatic backup failed**. If the panel shows an unknown status, hover over it to see the raw status or click it to copy that text.

Click the small app icon at the bottom right for these commands.

| Menu item | What it opens or does |
| --- | --- |
| Settings | Opens the app's settings. The shortcut is Command-comma. |
| Set Up… | Reopens the setup window. |
| Check for updates... | Checks the update feed configured for the installed app, when available. |
| Browse Time Machine Backups | Opens Apple's Time Machine browser. |
| Time Machine Settings | Opens Time Machine in macOS System Settings. |
| Send Feedback... | **Submit New Feedback...** opens the project's issue form. **Browse Open Tickets...** opens its issue list. |
| Support the Developer... | Opens the author's **GitHub Sponsors...** or **Buy Me a Coffee...** page. |
| Quit | Closes TimeMachineStatus. The shortcut is Command-Q. |

### Settings

**General** has **Launch at Login**, **Automatically check for updates**, and **Log Level**. Changing the log level requires restarting the app. Under **Notifications**, turn on **Notify me about backup problems** and choose **1 day**, **3 days**, or **1 week** under **Warn after no backup for**. The default is 1 day. If the app can't read Time Machine's settings, this tab also shows **Grant Access**.

![General settings with backup notifications enabled and the wait set to one day](images/notification-settings.png)

**Appearance** controls the menu bar item. You can change its horizontal padding and background color, switch to bold text or a bold icon, and choose whether to show the status, percentage, or an animated icon. Vertical padding and corner radius appear with a visible background color. Spacing appears if status or percentage is enabled. **Default** clears the background color. **Reset To Default** restores the appearance settings except **Animate Icon**, which you can switch separately.

**About** shows the app version and build number, the author's website, and a **Check for updates...** button.

## Backup alerts

Turn on alerts in TimeMachineStatus and allow them in macOS. The app needs to be running to check for these eight conditions.

| Notification | When it appears and when it repeats | What to do |
| --- | --- | --- |
| Backup failed | The latest recorded attempt on a disk is newer than its latest successful backup, or there's an attempt with no recorded success. The same attempt is reported once. A new failed attempt on the same disk can trigger another alert 24 hours after the previous one. If Time Machine records a successful backup to that disk after the failure you were warned about, the wait is cleared. | Open Time Machine settings from the alert. Check that the disk is reachable, look for an error, and try a backup again once you've addressed it. |
| Time Machine is off | Time Machine reports that automatic backups are off for 10 minutes. It reminds you every 24 hours while the condition persists. | Open the alert and set an automatic backup frequency in Time Machine. |
| No recent backup | The latest recorded backup across all disks is older than the wait you chose, or Time Machine has no completed backup on record. The condition must be seen for 10 minutes. It reminds you every 24 hours. This alert is held back while a backup is running or when automatic backups are explicitly off. | Check Time Machine settings. Connect or select a backup disk and start a backup if needed. |
| Can't check your backups | The app sees unreadable settings, or its last successful read is over an hour old. It alerts after 10 minutes of seeing the problem, then every 24 hours if it continues. | Click the alert to open the app's settings. If you see **Grant Access**, select the settings file as described above. |
| Backup disk almost full | Time Machine reports less free space than the larger of 5% of capacity or 10 GB. It can notify on the first check that sees this and then every 7 days per disk while space remains low. | Open Time Machine settings and check the disk. If Time Machine runs out of room, consider using a larger backup disk. |
| Backup seems stuck | A running backup makes no progress for a long time: about 1 hour while copying, 90 minutes to 3 hours while finding changes, longer for a first backup. Time while the Mac sleeps doesn't count. It reminds you at most once a day. | Stop the backup from the TimeMachineStatus menu and start it again. If it keeps getting stuck, check the disk in Time Machine settings. |
| Can't reach backup disk | Time Machine keeps looking for the disk for 15 minutes, or several backup attempts over an hour end before reaching it. It stays until Time Machine reaches the disk again. It reminds you at most once a day. | Make sure the disk is turned on and connected to your Mac or network. |
| Backup won't fit | While copying, the backup needs more space than the disk has free, and the disk has few backups to remove or the backup is larger than half the disk. It reminds you at most once a day per disk. | Free up space on the disk, raise its space limit, or exclude large folders from the backup in Time Machine settings. |

During a backup, the app holds back failure and low-space alerts for the disk in use. If it can't tell which disk is in use, it holds those alerts for all disks. A reminder comes on a check after its waiting time has elapsed, so it may arrive later if the Mac is asleep or the app is closed.

## Automatic backups are off

The card appears when Time Machine explicitly reports that automatic backups are off. Click **Turn On** to open Time Machine settings. With a backup disk already set up, click **Options** and set **Back up frequency** to **Automatically every hour**. If you have no disk set up, click **Add Backup Disk**.

![Automatic backups are off card above the Destinations list, with mock backup data](images/automatic-backups-off.png)

If no backup disk is set up and Time Machine hasn't saved an automatic-backup setting, there is no card. Open **Time Machine Settings** from the app's menu to set up a disk.

## What the app can tell you

TimeMachineStatus reads Time Machine's own status and records. A recent backup date tells you when Time Machine recorded a completed backup. It can't tell you whether a particular file is included or whether you'll be able to restore it. Check **Options** in Time Machine settings for excluded folders or external drives. The app can only display excluded paths it reads from Time Machine's settings. Save files you need to recover in a folder you've confirmed Time Machine backs up. Temporary folders aren't safe for those files. [Apple's guide to excluding files from Time Machine](https://support.apple.com/en-gb/guide/mac-help/-mh15622/mac)

The app can show the current backup count. It doesn't alert you when older backups disappear and the available history gets shorter.

## Troubleshooting

### No alerts

Open **Settings**, then **General**, and check that **Notify me about backup problems** is on. Keep the app running, or enable **Launch at Login** so it can open when you sign in. Check the wait under **Warn after no backup for**. Some problems must last 10 minutes before the first alert, and the app limits repeat reminders.

### Notifications were denied

In **Settings** > **General** > **Notifications**, click **Allow Notifications** if macOS hasn't asked yet. If permission was denied or banners are off, click **Open Notification Settings**. Enable notifications for TimeMachineStatus and select **Banners** or **Alerts**. If the setting is correct and you still don't see banners, check whether a Focus is silencing notifications. [Apple's guide to notification settings](https://support.apple.com/en-nz/guide/mac-help/mh40583/mac)

### The app can't read Time Machine settings

Use **Grant Access** in setup, in **Settings** > **General**, or on the backup panel when the permission warning appears. Choose `com.apple.TimeMachine.plist` and click **Select**. If you don't see that file, check Time Machine in macOS System Settings to see whether a backup disk is configured.

### Finding Changes takes hours

**Finding Changes** is Time Machine comparing files with the last backup. The app shows the count it gets from Time Machine. If this phase makes no progress for 90 minutes (3 hours when Time Machine reports no counts), the app shows **Backup seems stuck**. Keep the backup disk connected and check Time Machine in System Settings for a problem. Preparation can take longer after an interrupted backup, a system update, or several days without a backup. [Apple's guidance on the preparing stage](https://support.apple.com/en-mide/guide/mac-help/mh26836/27/mac/27)

### The backup disk is full

Time Machine deletes older backups to make room as the disk fills up. A low-space warning can appear while backups are still succeeding. If Time Machine says it has run out of space, Apple recommends connecting a new disk and selecting it in Time Machine settings. [Apple's guidance on a full backup disk](https://support.apple.com/en-euro/guide/mac-help/mh15137/27/mac/27)

## Uninstall

1. In the app's **Settings** > **General**, turn off **Launch at Login** if enabled. If macOS controls the setting, remove or disable TimeMachineStatus in **System Settings** > **General** > **Login Items**.
2. Choose **Quit** from the app's menu.
3. If you installed the official app with Homebrew, run `brew uninstall --cask timemachinestatus`. For an app installed by hand, move TimeMachineStatus from Applications to the Trash.

Time Machine backups and scheduling are managed separately in macOS.
