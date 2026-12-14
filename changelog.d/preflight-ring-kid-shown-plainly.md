### Security

- `scripts/preflight.sh`'s release-ring check names the `kid` of a ring record it has no key for
  only when that `kid` is 1 to 64 letters, digits, `.`, `_` or `-`; any other value is shown as
  `(not shown)`, as `scripts/release_gate.py` already does. Before, the check printed the record's
  `kid` as it was, before anything had verified the record, so its text could alter what the
  terminal showed around the failure. Which records the check accepts or refuses, and its exit
  codes, are unchanged. No change to the module itself.
