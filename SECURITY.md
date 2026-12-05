# Security

Please report vulnerabilities privately through
[GitHub security advisories](https://github.com/gsus67/omarchy-trcc/security/advisories/new)
instead of a public issue.

Every change runs, in CI:

- the Python tests, including static QML checks: every text element renders
  plain text and the panel QML references no remote URL;
- the native engine build and self-tests (theme validation, plain-text theme
  names, path boundaries, power sources);
- the same self-tests built with AddressSanitizer and UndefinedBehaviorSanitizer,
  so memory errors, leaks or undefined behaviour fail the build;
- CodeQL `security-extended` analysis for C++, Python and the workflows;
- zizmor for the workflows, ShellCheck for the scripts and a `systemd-analyze
  security` threshold for the root power relay;
- OpenSSF Scorecard (weekly and on `main`) for the repository's security
  practices.

## Privileged actions

Install and updates never ask for root. Root is only requested in two places,
always on demand:

- `setup.sh` (optional) uses `sudo` once to install the udev rule and the
  root power relay; `uninstall.sh --purge` removes them.
- The panel's **Restart driver** button runs
  `bin/omarchy-trcc-restart-driver.sh` as the user. Only when the display has
  dropped off the bus does it call `pkexec` (polkit asks for your password),
  and then only to run a fixed `/bin/sh` snippet that writes `1` and then
  always `0` (also on a signal) to the `disable` file of that one USB port in
  sysfs. The port path is passed as an argument, never interpolated into the
  snippet, and is derived from a validated `bus-port[.port]` name. The script
  never touches the whole xHCI controller and leaves ports that hold another
  device alone. Messages shown in the panel and notifications drop control
  characters and never echo an unvalidated USB id.
