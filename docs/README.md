# WindowHarbor documents

This page lists the documents and says what each one is for.

## For everyone

- [README](../README.md): what the app does and how to try it.
- [Product idea](product-idea.md): the problem behind the app and the behavior we want.
- [Limits](limits.md): what does not work yet, what has been checked and on what.
- [Local diagnostic archives](diagnostics/local-archives.md): what the diagnostic ZIP
  contains and how to share it safely.

## For developers

- [High-Level Design](architecture/high-level-design.md): purpose, flow and boundaries.
  Start here.
- [Architectural Design](architecture/architectural-design.md): components, algorithms and
  known departures from the requirements.
- [Releases](releases.md): test builds, versions, updates and publishing the source.
- [System log diagnostics](diagnostics/README.md): an optional research tool.
- [Contributing](../CONTRIBUTING.md), [tests](../Tests/README.md) and
  [rules for people and agents](../AGENTS.md).

## Status words

The documents use these words in one sense only:

- **Implemented in code**: the path exists in `Sources/`. This does not prove that it is
  correct.
- **Covered by tests**: checked with stand-ins for windows, displays and time. Real
  Accessibility is not used.
- **Not verified manually**: nobody has recorded a check on real windows and monitors.
- **Experiment**: behavior without accepted compatibility. It may already be in the app.
- **Plan**: further work that is not in the code.
- **Historical decision**: an earlier boundary, kept apart from current behavior.

When behavior changes, update the matching document and its status.
