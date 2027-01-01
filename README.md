# Prism Tasks

<img src="docs/media/prism-icon.png" alt="Prism Tasks app icon" width="104" height="104" align="right">

Prism Tasks is a native macOS app for Google Tasks. It uses SwiftUI and Apple system frameworks. It requires macOS 14 or newer and has no third-party dependencies.

[Visit the Prism Tasks website](https://sagmua.github.io/prism-tasks/).

**Prism runs on your Mac. No Prism server receives or stores your data.** The app, Quick Capture, and CLI sync changes directly with your Google Tasks account as soon as you save them. Sign-in tokens stay in macOS Keychain, and extra reminders stay on your Mac.

The bundled `prism` CLI gives scripts and AI agents a way to manage tasks through a local shell. [Get the copy-and-paste agent prompt](AGENT-PROMPT.txt).

## Demos

### Workspace

Check off a task in Today, then switch to the board or calendar.

![Prism Tasks in dark mode, completing a task and switching from Today to the board and calendar](docs/media/workspace-dark.gif)

### Quick Capture

With Prism running in the menu bar, press **Control–Shift–Space** from the desktop or another app. Add a task and pick a due date while Prism’s main window stays closed.

![Quick Capture opens over an empty desktop in dark mode, saves a task with a due date, then returns to the desktop](docs/media/quick-capture-dark.gif)

## Install

On first launch, choose **Continue** on the welcome screen. If macOS asks for Keychain access, choose **Allow** so Prism can read its saved Google sign-in details.

### Release DMG (recommended)

1. Download the macOS ZIP from the [latest GitHub release](https://github.com/sagmua/prism-tasks/releases/latest) and unzip it.
2. Open the extracted DMG and drag **Prism Tasks** into **Applications**. The same DMG works on Apple silicon and Intel Macs running macOS 14 or later.
3. Open Prism. The download isn’t notarized, so macOS may block the first launch. If it does, verify you downloaded from the official release, then go to **System Settings → Privacy & Security → Open Anyway** and confirm.
4. Choose **Explore Demo** to try Prism without signing in, or [set up Google Tasks](#connect-google-tasks) with your own Google Cloud project.

### Build from source

Install Xcode, then build and open the app:

```bash
git clone https://github.com/sagmua/prism-tasks.git
cd prism-tasks
./build.sh
open "Prism Tasks.app"
```

Then follow the same Google setup as the release DMG.

## Connect Google Tasks

Set up your own Google Cloud project once. The DMG and default source build both use the Desktop OAuth client you import. Requests count against your project’s Google Tasks quota, and Prism syncs directly with Google.

1. Choose a Google Auth Platform setup:
   - **One Google account (recommended):** Open [Personal mode onboarding](https://console.cloud.google.com/auth/overview/personal) with the Google account you use for Tasks. Create a Personal mode project and generate a **Desktop app** client. Only the account that creates the project can sign in. Personal mode doesn’t require OAuth verification or a website and has no seven-day testing expiry. Google doesn’t let you switch a Personal project to External later.
   - **Multiple Google accounts:** Use a separate project in [Google Auth Platform](https://console.cloud.google.com/auth/overview). Choose **External → Testing** and add each account under **Test users**, or choose **Internal** if all accounts belong to the same eligible Google Workspace organization. Under [Data Access](https://console.cloud.google.com/auth/scopes), configure `https://www.googleapis.com/auth/tasks` and the OpenID, email, and profile scopes Prism uses to identify accounts. Under [Clients](https://console.cloud.google.com/auth/clients), create a **Desktop app** client. External testing grants for Tasks expire after seven days; reconnect when prompted.
2. In the same project, [enable the Google Tasks API](https://console.cloud.google.com/apis/library/tasks.googleapis.com) and download the Desktop client JSON. The desktop flow doesn’t need a redirect URL entered manually.
3. In Prism, choose **Connect Google → Import Client JSON… → Continue to Google**. Sign in and approve access in your browser. For multi-account setup, import the client once, then add other authorized accounts from Prism’s account menu. Prism uses one OAuth client for all connected accounts; remove those accounts first if you need to switch to a different client.

Prism stores the imported client and each account’s tokens in macOS Keychain. Keep the original JSON out of Git. Workspace administrators can restrict which OAuth clients are allowed.

## Use Prism

- Choose **Explore Demo** to try the interface with editable sample tasks. Demo changes are temporary and stay in the app.
- Open the account menu to add or switch Google accounts, reconnect an expired grant, or remove a local account. You can also revoke Prism’s access in your [Google Account connections](https://myaccount.google.com/connections).
- **Today** shows due and overdue tasks. **Upcoming** groups future due dates. **Calendar** shows a month grid of scheduled tasks. Drop a task on a date to reschedule it.
- In **All Tasks** or a list, switch between List, Board, and Compact. Choose **List order** in view options to drag a task above another. Drag across board columns or onto a sidebar list to move it. Task menus also support moving and nesting tasks.
- Click a task to edit its title, notes, or due date. Click its circle to complete or reopen it. The task menu includes **Add Subtask** and **Delete Task**. Use **+** beside **My Lists** or a list’s context menu to manage lists.
- Search titles, notes, and list names with **⌘F**. Use **⌘N** for a new task and **⌘R** to refresh from Google Tasks on demand. Prism also checks for changes after sign-in, when you switch accounts or activate the app, and periodically while running. Active sessions keep their latest loaded tasks in memory.
- Open **Quick Capture** with **⌃⇧Space** while the app is running, or select it from the menu bar. To set a due date, click the calendar button, choose a day, and click **Done**. Click the date to change it or select **Clear** to remove it. Quick Capture uses the text you enter as the title.
- Allow macOS notifications when Prism asks. Open tasks notify at 9:00 AM local time on their due date. Use **Reminder…** when creating or editing a task or in Quick Capture to add a second notification date, including for tasks without a due date. Choose today or a later date. A task or reminder added after 9:00 AM for today notifies shortly after syncing. Extra reminder dates are stored on this Mac. Prism updates scheduled alerts when it syncs changes from Google Tasks.
- The calendar in Prism shows Google Tasks dates. Google's public [Tasks API](https://developers.google.com/workspace/tasks/reference/rest/v1/tasks) supports date-only scheduling and does not expose a task's scheduled time or recurrence settings. Google Calendar events, widgets, and MCP are outside this build.

## Command line

The app bundle includes **prism**. Run `./prism --help` from the project directory, or put the app’s `Contents/MacOS` directory on your `PATH` to call `prism` anywhere. The CLI starts Prism Tasks in the background when needed. Sign in to Google from the Mac app. The CLI reuses this session over a per-user Unix socket. It has no network listener, separate Google sign-in, or API key. Turn it off under **Settings → Allow the local Prism CLI**. While enabled, programs running as your macOS user can access tasks.

```bash
./prism accounts
./prism lists
./prism tasks list --list "My Tasks" --status all --limit 25
./prism tasks create --list "My Tasks" --title "Send the notes" --due 2027-01-15
./prism tasks edit --list "My Tasks" --task TASK_ID --clear-due
./prism tasks complete --list "My Tasks" --task TASK_ID
./prism --demo tasks create --list Studio --title "Try the CLI"
```

With multiple connected accounts, add `--account name@example.com` to scope each command. A CLI command never changes the account selected in the Mac window. `--demo` uses temporary sample tasks independently of the selected account. A list can be identified by its exact name or by the ID returned by `prism lists`. Use IDs in automation.

The CLI prints a JSON object for every command. Successful commands return `{"ok":true,"result":{...}}`. Failures return `{"ok":false,"error":{"code":"...","message":"..."}}` and exit with status 1, or status 2 for invalid command syntax. Task listing supports `--query`, `--due`, `--status`, `--limit`, and `--offset`. Pass `nextOffset` as `--offset` when the result contains another page. Due dates are `YYYY-MM-DD`. `prism sync` explicitly reloads tasks from Google. Other commands reuse a snapshot for up to five seconds. If Prism returns `busy`, wait for the active write to finish.

Other commands include `tasks get`, `tasks reopen`, `tasks move`, `tasks delete`, and `lists create`, `lists rename`, and `lists delete`. Use `--parent TASK_ID` to create or move a subtask, and `--after TASK_ID` to set its position under the same parent. A move without `--parent` places the task at the top level. Deletion requires `--yes` and applies to the connected Google account. Deleting an assigned task can also delete the original Docs or Chat task.

## Use Prism with an AI agent

Copy [AGENT-PROMPT.txt](AGENT-PROMPT.txt) into your agent’s instructions, then ask it to list, create, or update your tasks. The prompt works with any model or harness that can run shell commands on the Mac where Prism is installed. Run `prism --help` to see the available commands. Sign into Google in Prism and keep **Settings → Allow the local Prism CLI** enabled.

The CLI runs locally. Prism doesn’t send tasks to an AI service on its own. If you use a cloud AI agent, its provider may receive the task details the agent reads.

Try asking your agent “Show me my open tasks due today” or “Add ‘Send the notes’ to My Tasks for tomorrow.” From a Terminal on the Mac, this checks the installed CLI against the demo workspace:

```bash
"/Applications/Prism Tasks.app/Contents/MacOS/prism" --demo tasks list --limit 1
```

## Rebuild or test

With Xcode selected, run `./build.sh` from this folder. The default build uses your Mac’s architecture and an ad hoc signature. Run `./test.sh` for the Swift tests and local socket checks. The Google API tests use fixtures.

GitHub Actions runs the same tests and builds the release DMG on macOS for pull requests targeting `main` and pushes to `main`. CI doesn't need Google credentials. Live Google sign-in is covered by the [release smoke test](#end-to-end-release-smoke-test).

## Package a GitHub release

For a local packaging test, run `./package-dmg.sh --local-test`. It builds a universal app and writes a clearly labeled local-test DMG and checksum to `dist/`.

Public release DMGs don’t bundle an OAuth client. Users import their own Desktop client during setup. Only local test DMGs accept an optional `--oauth-client` for testing bundled sign-in.

Build from the commit you intend to tag and run:

```bash
./test.sh
./package-dmg.sh --release
```

The script ad hoc signs the universal app and bundled CLI, then creates and verifies an unsigned, unnotarized DMG and generates its SHA-256 checksum. It uses the app version in `Tools/Info.plist` for the filename. No Apple Developer membership is required.

Run the [end-to-end release smoke test](#end-to-end-release-smoke-test) before publishing. Test both architectures when available. Create a Git tag matching the version and attach the DMG and checksum to a **draft** GitHub Release. For version 0.1.0 with the tag already on GitHub:

```bash
gh release create v0.1.0 \
  dist/Prism-Tasks-0.1.0.dmg dist/Prism-Tasks-0.1.0.dmg.sha256 \
  --draft --verify-tag --title "Prism Tasks 0.1.0" --generate-notes
```

Download the DMG from the draft in a browser and verify the first-launch steps on a clean Mac. Include the macOS requirement and link to the [installation instructions](#release-dmg-recommended) in the release notes. Apple and GitHub document the [DMG packaging](https://developer.apple.com/documentation/xcode/packaging-mac-software-for-distribution) and [release publication](https://docs.github.com/en/repositories/releasing-projects-on-github/managing-releases-in-a-repository) workflows.

### End-to-end release smoke test

Use a clean macOS user or VM and a Google test account with its own Personal-mode project. Keep the Desktop client JSON outside Git.

1. Mount the release DMG, install Prism, and open it. Choose **Explore Demo** and run `/Applications/"Prism Tasks.app"/Contents/MacOS/prism --demo tasks list --limit 1`. Expect one sample task without setting up Google.
2. Leave demo mode, choose **Connect Google → Import Client JSON… → Continue to Google**, and approve access in the browser as the account that created the Personal-mode client. Expect Prism to return from consent and load the test account’s lists.
3. Use a disposable list. Create a uniquely named task in Prism and confirm it appears in [Google Tasks](https://tasks.google.com/). Complete it in Google Tasks, then choose **Sync Google Tasks** in Prism and confirm it shows as completed. Run the bundled CLI with `tasks list --list LIST_ID --query "YOUR TEST TITLE" --status all` and confirm it reports the same completed task.
4. Quit and reopen Prism, then sync again. Confirm the account stays connected without reimporting the JSON. Remove the disposable list after the test.

The automated checks in `./test.sh` use local fixtures and exercise the OAuth callback and CLI socket. They don’t replace the live Google consent and sync steps above.

## Funding

If Prism is useful to you, you can [support its development on Ko-fi](https://ko-fi.com/sagmua). Contributions are optional.

## License

Prism Tasks is licensed under the [MIT License](LICENSE).
