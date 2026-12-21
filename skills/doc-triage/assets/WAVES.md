# Waves

Slices of the source document, in execution order. Wave 1 is the **vertical
slice**: the thinnest path through every layer, proven end to end by the
integration gate's smoke step. Once a wave verifies, the loop triages the next
planned wave on its own (doc-triage chain mode); nobody re-triages by hand.

Status values: planned (not yet triaged), queued (tasks emitted), verified
(integration gate green), escalated (slice-review needed).

| wave | slice | source | status |
|---|---|---|---|
| 1 | <vertical slice: the one path that crosses every layer> | <doc § …> | queued |
| 2 | <next slice> | <doc § …> | planned |
