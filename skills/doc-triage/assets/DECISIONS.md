# Decision ledger

The decisions only the owner can make — gathered in one batch by triage
(doc-triage Phase 2), answered once at gate 1, never re-asked.

How to answer, per row:

- set `status` to `answered` and fill `answer` (an empty answer means the
  recommended default is accepted);
- or set it to `deferred`: the loop implements the path parametrically with
  the recommended default and marks the output `INDICATIVE(<id>)`; the row
  comes back in the release PRs. `agent approve` defers whatever is still `open`.

One row per decision, no `|` inside a cell (use `/`). Rows raised during the
run (`D-<task>-<n>`) are appended as `deferred` by the orchestrator.

| id | question | options | default | impact | status | answer |
|---|---|---|---|---|---|---|
