# Epics

Groups of tickets a human thinks in — from the PRD's epics when `agent plan`
wrote one. On GitHub each epic is a parent issue whose sub-issues are its
tickets; it closes when its last ticket merges and no planned wave remains.
Tickets cite their epic with `epic: <id>`; scheduling ignores it (`deps` rules).

| epic | title | wave | covers |
|---|---|---|---|
| E1 | <epic title> | 1 | FR-1, FR-2 |
