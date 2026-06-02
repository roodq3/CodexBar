# Bluetooth Data Push Protocol

CodexBar can push the latest refreshed usage summary to a paired Bluetooth LE device, currently targeted at
`m5cardputer`. The device should expose the GATT service and characteristics below, then receive UTF-8 frame strings
written by CodexBar.

## GATT

| Type | UUID | Direction | Notes |
| --- | --- | --- | --- |
| Service | `C0DE7BA5-0001-4B1E-8D7A-5C0D3B7A0001` | Device advertises | CodexBar scans for this service. |
| Snapshot characteristic | `C0DE7BA5-0002-4B1E-8D7A-5C0D3B7A0001` | CodexBar writes | Must support write with response. |
| ACK characteristic | `C0DE7BA5-0003-4B1E-8D7A-5C0D3B7A0001` | Device notifies | Optional/reserved. CodexBar subscribes if notify is available. |

CodexBar filters discovered peripherals by advertised/peripheral name. The default target substring is
`m5cardputer`, configurable in Settings > Bluetooth.

## Frame Format

Each BLE write contains one UTF-8 text frame:

```text
CB1|<message-id>|<chunk-index>|<chunk-count>|<crc32>|<base64url-json-bytes>
```

Fields:

| Field | Type | Description |
| --- | --- | --- |
| `CB1` | string | Protocol marker and frame version. |
| `message-id` | string | UUID generated per payload push. All chunks for one JSON payload share it. |
| `chunk-index` | integer | Zero-based chunk index. |
| `chunk-count` | integer | Total number of chunks in this message. |
| `crc32` | unsigned integer | CRC32 of the complete raw JSON byte payload, not the encoded chunk. |
| `base64url-json-bytes` | string | Base64 URL-safe encoding of this chunk's raw JSON bytes, with padding removed. |

Chunk size is chosen dynamically from the peripheral write size. CodexBar currently caps raw chunks at 128 bytes and
uses `.withResponse` writes, so the device should acknowledge each BLE write at the ATT layer.

## Reassembly

The device should:

1. Split incoming UTF-8 frame strings on `|`.
2. Reject frames where the marker is not `CB1` or the field count is not 6.
3. Group frames by `message-id`.
4. Reject duplicate `chunk-index` values.
5. Wait until `chunk-count` chunks have arrived.
6. Sort chunks by `chunk-index`.
7. Base64 URL-decode each chunk and concatenate the bytes.
8. Compute CRC32 over the concatenated JSON bytes and compare it to `crc32`.
9. Decode the resulting JSON as UTF-8.

Base64 URL decoding mapping:

```text
- -> +
_ -> /
restore = padding until length is divisible by 4
```

CRC32 uses the standard reversed polynomial `0xEDB88320`, initial value `0xFFFFFFFF`, and final bitwise inversion.

## JSON Payload

CodexBar encodes dates as ISO 8601 strings and sorts JSON keys. The top-level payload is:

```json
{
  "generatedAt": "2026-06-02T13:14:15Z",
  "providers": [
    {
      "codeReviewRemainingPercent": 82.5,
      "creditsRemaining": 12.34,
      "id": "codex",
      "name": "Codex",
      "rows": [
        {
          "id": "primary",
          "percentLeft": 66.0,
          "title": "Primary"
        }
      ],
      "status": "ok",
      "tokenUsage": {
        "currencyCode": "USD",
        "periodCostUSD": 1.23,
        "periodLabel": "Last 30 days",
        "periodTokens": 123456,
        "sessionCostUSD": 0.12,
        "sessionLabel": "Session",
        "sessionTokens": 1234
      },
      "updatedAt": "2026-06-02T13:14:10Z"
    }
  ],
  "reason": "refresh",
  "schema": "codexbar.bluetooth.snapshot",
  "version": 1
}
```

### Top-Level Fields

| Field | Type | Required | Description |
| --- | --- | --- | --- |
| `schema` | string | yes | Payload type marker. Always `codexbar.bluetooth.snapshot`; use it to reject unrelated messages. |
| `version` | integer | yes | Payload schema version. Current value: `1`; device firmware should branch on this before parsing. |
| `generatedAt` | ISO 8601 string | yes | Time CodexBar generated the full snapshot. Use it as the "data as of" timestamp. |
| `reason` | string | yes | Why CodexBar pushed this payload. Usually `refresh`; useful for diagnostics, not primary UI. |
| `providers` | array | yes | Enabled providers included in the snapshot. Each item is one service/account source to display. |

### Provider Fields

| Field | Type | Required | Description |
| --- | --- | --- | --- |
| `id` | string | yes | Stable provider identifier, for example `codex`, `claude`, or `openai`. Use this for icons, colors, or layout rules. |
| `name` | string | yes | Human-readable provider name. Use this as the label if the device does not have a provider-specific icon. |
| `updatedAt` | ISO 8601 string | yes | Last successful data update time for this provider. It can be older than `generatedAt` when cached/stale data is shown. |
| `status` | string | yes | Health state for this provider. See "Status Values" below. |
| `rows` | array | yes | Quota/usage windows represented as remaining percentages. This is the primary display data. |
| `creditsRemaining` | number/null | no | Remaining paid/API credits when the provider reports a credit balance. Display as a numeric balance, not a percent. |
| `codeReviewRemainingPercent` | number/null | no | Remaining code-review quota as a percent. This is separate from normal usage rows. |
| `tokenUsage` | object/null | no | Token and cost summary when available. Use it for secondary/detail screens; not all providers support it. |

### Row Fields

| Field | Type | Required | Description |
| --- | --- | --- | --- |
| `id` | string | yes | Stable row identifier. Common values are `primary`, `secondary`, `tertiary`; provider-specific ids may also appear. |
| `title` | string | yes | Label for the usage window, for example a session, weekly, monthly, or plan-specific quota lane. |
| `percentLeft` | number/null | no | Remaining quota percentage for this row, from `0` to `100` when known. Lower values mean less quota left. |

### Token Usage Fields

| Field | Type | Required | Description |
| --- | --- | --- | --- |
| `sessionLabel` | string | yes | Display label for the current short window, usually the current coding/session window. |
| `sessionTokens` | integer/null | no | Number of tokens consumed in the current session window. |
| `sessionCostUSD` | number/null | no | Estimated or reported cost for the current session window in USD. |
| `periodLabel` | string | yes | Display label for the longer aggregate window, usually last 30 days. |
| `periodTokens` | integer/null | no | Number of tokens consumed in the longer aggregate window. |
| `periodCostUSD` | number/null | no | Estimated or reported cost for the longer aggregate window in USD. |
| `currencyCode` | string | yes | Currency code for cost fields. Current implementation uses USD-denominated fields. |

## Business Semantics

The payload is a compact display snapshot, not a raw provider API response. Device firmware should treat it as the
complete current state and replace the previous screen model after a valid reassembled message.

### Recommended Display Priority

1. Show one card/line per item in `providers`.
2. Use `provider.name` as the main label and `provider.status` as the health indicator.
3. Show `rows` as the primary quota display. For each row, render `title` plus `percentLeft`.
4. If `creditsRemaining` is present, show it as a balance, for example `Credits 12.34`.
5. If `codeReviewRemainingPercent` is present, show it as a separate percent metric, for example `Review 82%`.
6. If `tokenUsage` is present and the device has room, show session/period token or cost details on a detail screen.

### Status Values

| Value | Business Meaning | Suggested Device Behavior |
| --- | --- | --- |
| `ok` | CodexBar has current usable data for this provider. | Display normally. |
| `stale` | CodexBar is showing cached or potentially old data. | Display values but mark them stale, dimmed, or with an age indicator. |
| `error` | The latest refresh for this provider failed. The payload may still contain the last known summarized values. | Keep displaying values if present, but show an error indicator. |
| `disabled` | The provider is disabled or unavailable in CodexBar. | Hide it or display it as inactive. In normal payloads disabled providers are usually filtered out. |

### Percent Fields

`percentLeft` and `codeReviewRemainingPercent` are remaining-quota percentages:

```text
100 = full quota remains
50  = half quota remains
0   = quota exhausted
```

They are not "used percent". If the device wants a progress bar that fills as usage increases, compute:

```text
usedPercent = 100 - percentLeft
```

Values may contain decimals. For small screens, round to the nearest integer for display.

### Missing and Null Values

Providers expose different data. The device must tolerate missing or null optional fields:

| Field | When It May Be Missing or Null | Device Behavior |
| --- | --- | --- |
| `creditsRemaining` | Provider has no credit balance concept or CodexBar has no balance data. | Do not show a credits line. |
| `codeReviewRemainingPercent` | Provider has no separate code-review quota. | Do not show a review quota line. |
| `tokenUsage` | Provider does not expose token/cost summary. | Do not show token/cost detail UI. |
| `sessionTokens`, `sessionCostUSD`, `periodTokens`, `periodCostUSD` | Token or cost field is unknown for that provider/window. | Hide only the unknown sub-field. |
| `percentLeft` | A row label exists but the percent could not be computed. | Hide the row or show `--`. |

### Time Fields

`generatedAt` is the time of the overall pushed snapshot. `provider.updatedAt` is the data age for a specific provider.
For freshness UI, prefer provider-specific `updatedAt`; for "last message received" UI, use `generatedAt` or the local
receive time.

### Reason Field

`reason` explains the trigger for the push. Current common value:

| Value | Meaning |
| --- | --- |
| `refresh` | CodexBar refreshed or rebuilt the usage snapshot. |

Future values may be added. Unknown values should not break display.

## Privacy

The Bluetooth payload intentionally omits account identity, email addresses, plan owner metadata, and raw provider error
text. It only sends summarized usage/quota fields suitable for display on a small external device.

## Implementation References

- `Sources/CodexBar/BluetoothSnapshotPayload.swift`: JSON schema, encoder, frame codec, CRC32.
- `Sources/CodexBar/BluetoothUsageBridge.swift`: CoreBluetooth service/characteristic UUIDs and write flow.
- `Sources/CodexBar/UsageStore+WidgetSnapshot.swift`: refresh-time payload construction and enqueue.
