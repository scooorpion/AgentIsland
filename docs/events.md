# Custom agents · 接入其他 Agent

Append one UTF-8 JSON object per line to `~/Library/Application Support/Agent Island/events.jsonl`. Create the directory if needed. Send only display metadata.

将以下示例中的时间替换为当前时间，逐行追加到上述文件，每行以换行符结尾。目录不存在时先创建。只写入需要展示的信息。

```jsonl
{"type":"activity","id":"demo:42","agent":"Demo","phase":"running","stage":"testing","title":"Run tests","timestamp":"2026-12-11T12:00:00Z"}
{"type":"activity","id":"demo:42","agent":"Demo","phase":"completed","title":"Run tests","timestamp":"2026-12-11T12:01:00Z"}
```

Use current ISO 8601 timestamps in increasing order. Reuse the same unique ID for each task. Events older than eight hours are hidden.

每个任务使用唯一的 `id`，更新时沿用该值。`timestamp` 使用递增的 ISO 8601 时间，超过八小时的示例不会显示。

- `phase` (required / 必填) — `running`, `waiting`, `completed`, `failed`, `stopped`, `unconfirmed`
- `stage` (optional / 可选) — `thinking`, `reading`, `editing`, `executing`, `testing`, `writing`, `planning`, `tool`
