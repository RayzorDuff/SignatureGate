# Historical v1.2.0 planning manifest CI

The November 30 CI failure was real source drift, not a changed dump token or
a browser/export regression. The draft at November 10 commit
`a9c311d375e9c4c54861747167254eecd073ceef` pins canonical schema SHA256
`6a374c0df207de90a27ffa988c4c70279357bfa4e8d9d738d7a765638e29f63c`.
The subsequent November 11 commit `63a69966f65b89d37ce55477baa17b1be0ab02aa`
changed Givebutter address handling in `apply_contributor_details_from_donation`
and its forward migration. It preserves incomplete addresses for review and
serializes concurrent contributor address updates. Current canonical schema hash
is `10b8db87c144a6044842082e3e165618c1feb7d86e93d4506cad77f2be8b8275`.

The old workflow incorrectly treated that historical planning manifest as a
manifest of today's schema. The existing checksum guard correctly rejected it.
No historical checksum, migration, release tag, source SQL, selected step or
environment-proof flag has been changed to obtain a pass.

`validate_historical_upgrade_manifest.py` requires the checked-in draft to remain
byte-identical to its exact November 10 Git source. It materializes only the
original schema and manifest-listed files into a temporary directory, then calls
the CURRENT unchanged validator against that immutable source. CI fetches full
Git history to make the exact objects available. No SQL is executed.

The historical regression suite copies today's validator and mutation tests into
that isolated source fixture, running all current CLI guards in normal and
optimized Python. It additionally rejects changed historical schema bytes,
changed migration bytes and an altered planning draft. A separate assertion
confirms that the same manifest still fails against today's canonical schema.
Thus a green historical job does not assert current-schema compatibility.

Local validation passed: all 24 historical dispositions, zero undisposed steps,
nine UNVERIFIED environment proofs and executable=false; four historical-context
tests, the complete three-test CLI mutation suite (normal and optimized cases),
and four protected-evidence tests. Current canonical SQL regressions and the
independent Appsmith export contracts remain separate CI coverage.

This only corrects the historical CI context. A current production upgrade still
needs a new reviewed source/dependency manifest and actual private environment
proofs. It does not authorize production migrations or unblock Test3 browser
acceptance by itself.
