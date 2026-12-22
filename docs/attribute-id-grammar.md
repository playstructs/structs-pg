# Attribute ID grammar

Attribute rows in `structs.planet_attribute`, `structs.struct_attribute`, and `structs.grid` use a composite string primary key:

```
<attr index>-<object type index>-<object index>[-<sub index>]
```

| Segment | Meaning |
|---------|---------|
| attr index | Attribute type number within that object family (e.g. planet `12` = mine clock, struct `1` = status) |
| object type index | Chain `objectType` enum: `0` guild, `1` player, `2` planet, `3` reactor, `4` substation, `5` struct, … |
| object index | Numeric index of that object |
| sub index | Optional; present on `typeCount` rows (`6-5-<structIndex>-<sub>`) |

Examples:

- Planet index `7` mine clock → `12-2-7` (`attribute_type` = `blockStartOreMine`)
- Struct `5-42` status → `1-5-42` (`attribute_type` = `status`)
- Player ore on grid → `0-1-<playerIndex>` (`attribute_type` = `ore`)

Views that need a specific clock usually look up by the short form `'<attr>-' || object_id` (for example `'12-' || struct.location_id`), which is equivalent because `object_id` is already `<objectType>-<index>`.

**Prefer stored string keys** (`blockStartOreMine`, `blockStartOreRefine`) over protobuf enum names (`planetBlockStartOreMine`, …) when filtering on `attribute_type`.

This repo does not contain Guild API markdown under `api/webapp/` or `schemas/`; copy or link this paragraph into those consumer docs where API clients look.

See also: [v0.21.0-ore-clocks-sync-state.md](v0.21.0-ore-clocks-sync-state.md) for planet attrs 11–15 and the label-repair migration.
