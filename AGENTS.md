# Prism Tasks development

Whenever you push a feature or fix to the Prism Tasks repository, update the system installation on this Mac as part of the same task.

- Build the pushed revision with `./build.sh` and install the signed bundle at `/Applications/Prism Tasks.app`.
- Keep `~/.local/bin/prism` launching the CLI bundled in the installed app at `/Applications/Prism Tasks.app/Contents/MacOS/prism`.
- Verify the installed bundle and run a read-only CLI smoke test, such as `prism --demo tasks list --limit 1`. Reopen the installed app if it was closed for the update.
