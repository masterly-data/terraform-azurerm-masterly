### Changed

- **`cut-release` tags only a candidate whose signed ring record is Stable.** Its inputs are now
  `candidate` (`vX.Y.Z-rc.N`) and `ring_record` (the candidate's latest ring record, a compact
  JWS), with the optional `summary`; the `version` and `commit` inputs are gone, and the version
  and the commit to tag are read from the record. `scripts/release_gate.py` verifies the record
  offline, as ES256 with `openssl`, against a public key pinned in `release/ring-keys.json` on
  `main` (alg, typ, kid and crit checked first; a key in the token's header is never read), checks
  it against the ring-record schema, and refuses a record that is not at ring `stable`, is
  withdrawn, is for another version than the candidate, or names other image digests than the
  commit's `MANIFEST.json` entry. The pinned keyset holds no key yet, so every record is refused
  until a reviewed pull request adds the ring-signing key. The release jobs move to the
  `production` Environment. No change to the module itself.
