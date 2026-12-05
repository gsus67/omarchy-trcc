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

The plugin does not use root. Install, updates and the panel never ask for it.
The only exception is the optional `setup.sh`, which you run yourself: it uses
`sudo` once to install the udev rule and the root power relay, and
`uninstall.sh --purge` removes them.

The panel's **Reconnect USB** button runs `bin/omarchy-trcc-restart-driver.sh`
as the user: it resets the display with `usbreset` only when it is on the USB
bus, restarts the user service and, if the display is missing from the bus,
asks you to replug the cable. Messages shown in the panel and notifications
drop control characters and never echo an unvalidated USB id.
