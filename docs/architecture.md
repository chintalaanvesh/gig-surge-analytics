# System Architecture — Gig Surge Analytics

## Overview

The system is composed of four n8n workflows that form a fully automated pipeline: from raw screenshot ingestion through to a conversational AI agent that riders can query in plain English.

---

## End-to-End Flow Diagram

```
┌─────────────────────────────────────────────────────────────────────────────┐
│                         INGESTION LAYER                                     │
│                                                                             │
│  [Google Drive Folder]                                                      │
│    surge screenshots (.jpg/.png)                                            │
│          │                                                                  │
│          ▼  (every 15 min via Schedule Trigger)                             │
│  ┌───────────────────────────────────────────────────────────────────┐      │
│  │  Workflow 01: Image Extraction Pipeline                           │      │
│  │                                                                   │      │
│  │  Schedule Trigger → List Drive Files → Filter Unprocessed         │      │
│  │       → Batch (10) → Extract Store ID → Download File            │      │
│  │       → [Loop] → GPT-4o Vision OCR → Wait (rate limit)           │      │
│  │       → Merge Store + OCR → Split Surge Blocks                   │      │
│  │       → Classify (milestone / per_order)                         │      │
│  │       → IF milestone → Parse Targets/Incentives → Append Sheet   │      │
│  │                └─ per_order → Parse Bonus/Per Order → Append Sheet│      │
│  └───────────────────────────────────────────────────────────────────┘      │
│          │                                                                  │
│          ▼  (appends rows to Google Sheets)                                 │
│  [Google Sheets: surge_data staging table]                                  │
└─────────────────────────────────────────────────────────────────────────────┘
          │
          ▼  (every 30 min via Schedule Trigger)
┌─────────────────────────────────────────────────────────────────────────────┐
│                         SYNC LAYER                                          │
│                                                                             │
│  ┌───────────────────────────────────────────────────────────────────┐      │
│  │  Workflow 02: Sheets → PostgreSQL Sync                            │      │
│  │                                                                   │      │
│  │  Schedule Trigger → Read All Sheets Rows → JS Transform           │      │
│  │       → Upsert to surge_data (ON CONFLICT DO UPDATE)              │      │
│  └───────────────────────────────────────────────────────────────────┘      │
│          │                                                                  │
│          ▼  (upserts to PostgreSQL)                                         │
│  [PostgreSQL: surge_data table + surge_analytics view]                      │
└─────────────────────────────────────────────────────────────────────────────┘
          │
          ▼  (on-demand via Chat Trigger)
┌─────────────────────────────────────────────────────────────────────────────┐
│                         QUERY LAYER                                         │
│                                                                             │
│  [Rider asks a question via chat interface]                                 │
│          │                                                                  │
│          ▼                                                                  │
│  ┌───────────────────────────────────────────────────────────────────┐      │
│  │  Workflow 03: Analytics Agent                                     │      │
│  │                                                                   │      │
│  │  Chat Trigger → GPT-4o Agent (system prompt + schema context)     │      │
│  │       ├─ Window Buffer Memory (10-turn context)                   │      │
│  │       └─ query_database tool ──────────────────────────────────┐  │      │
│  └────────────────────────────────────────────────────────────────│──┘      │
│                                                                    │        │
│  ┌─────────────────────────────────────────────────────────────────▼──┐     │
│  │  Workflow 04: SQL Tool (sub-workflow)                              │     │
│  │                                                                    │     │
│  │  Execute Workflow Trigger → Run SQL Query (Postgres)               │     │
│  │       → Format Result as JSON → return to Agent                   │     │
│  └────────────────────────────────────────────────────────────────────┘     │
└─────────────────────────────────────────────────────────────────────────────┘
```

---

## Workflow Node Breakdown

### Workflow 01 — Image Extraction Pipeline

| Node | Type | Purpose |
|------|------|---------|
| Schedule Trigger | `scheduleTrigger` | Polls Drive every 15 minutes |
| List Drive Files | `googleDrive` | Lists all files in the surge screenshots folder |
| Filter Unprocessed | `code` | Deduplication using workflow static data (file IDs) |
| Batch Files | `splitInBatches` | Processes 10 files per cycle to avoid timeouts |
| Code in JavaScript4 | `code` | Extracts store ID (e.g. "ES180") from filename |
| Download file | `googleDrive` | Downloads binary image for OCR |
| Edit Fields | `set` | Preserves store field across downstream nodes |
| Loop Over Items | `splitInBatches` | Inner loop: processes images one at a time |
| Analyze image | `openAi` | GPT-4o vision OCR — extracts raw text from screenshot |
| Wait | `wait` | 8-second delay per image to respect OpenAI rate limits |
| Merge | `merge` | Recombines store metadata + OCR text output |
| Code in JavaScript1 | `code` | Splits OCR text into individual surge card blocks |
| Code in JavaScript2 | `code` | Classifies each block as `milestone` or `per_order` |
| If | `if` | Routes milestone vs. per_order blocks to separate parsers |
| Code in JavaScript | `code` | Parses milestone: extracts date range, day, targets, incentives |
| Append row in sheet | `googleSheets` | Appends milestone rows to Google Sheets |
| Code in JavaScript3 | `code` | Parses per_order: extracts date, bonus amount |
| Append row in sheet1 | `googleSheets` | Appends per_order rows to Google Sheets |

### Workflow 02 — Sheets → PostgreSQL Sync

| Node | Type | Purpose |
|------|------|---------|
| Schedule Trigger | `scheduleTrigger` | Runs every 30 minutes |
| Get Sheet Rows | `googleSheets` | Reads all rows from the staging sheet |
| Transform Rows | `code` | Normalizes types, infers year from partial dates, builds upsert SQL |
| Upsert to PostgreSQL | `postgres` | Executes `INSERT ... ON CONFLICT DO UPDATE` |

### Workflow 03 — Analytics Agent

| Node | Type | Purpose |
|------|------|---------|
| Chat Trigger | `chatTrigger` | Exposes a public chat URL for rider queries |
| AI Agent | `agent` | GPT-4o agent with schema-aware system prompt |
| OpenAI GPT-4o | `lmChatOpenAi` | Language model powering the agent |
| Window Buffer Memory | `memoryBufferWindow` | 10-turn conversation context window |
| query_database | `toolWorkflow` | Tool that calls Workflow 04 to run SQL queries |

### Workflow 04 — SQL Tool (Sub-workflow)

| Node | Type | Purpose |
|------|------|---------|
| Execute Workflow Trigger | `executeWorkflowTrigger` | Entry point called by Workflow 03's tool node |
| Run SQL Query | `postgres` | Executes the SQL SELECT query against PostgreSQL |
| Format Result | `code` | Serializes rows to a JSON string for agent consumption |

---

## Data Flow Detail

### Surge Screenshot → Google Sheets

1. Screenshot uploaded to a monitored Google Drive folder.
2. Workflow 01 polls the folder, skipping already-processed file IDs (tracked in workflow static data).
3. Each image is downloaded and sent to GPT-4o Vision with a focused OCR prompt.
4. The raw text response is split into surge card blocks using regex on known delimiters ("Daily Surge Incentive").
5. Each block is classified by detecting `+N/order` patterns (per_order) or `DayName_TimeOfDay` patterns (milestone).
6. Separate parsing code nodes extract structured fields from each block type.
7. Structured rows are appended to Google Sheets (staging area).

### Google Sheets → PostgreSQL

1. Workflow 02 reads all rows from Sheets on a 30-minute schedule.
2. A JavaScript transformation normalizes data: infers 4-digit years from partial date strings, converts text integers to proper types, handles NULL/NA values.
3. Each row is upserted to PostgreSQL using `ON CONFLICT (store, start_date, start_time) DO UPDATE`, ensuring idempotent syncs.

### Rider Query → SQL → Natural Language Answer

1. Rider types a question into the n8n chat interface.
2. GPT-4o receives the question plus a detailed system prompt containing the full schema, SQL rules, and surge economics definitions.
3. The agent determines the appropriate SQL SELECT query and calls the `query_database` tool.
4. The SQL tool (Workflow 04) executes the query against PostgreSQL and returns JSON rows.
5. GPT-4o interprets the results and responds in plain English with actionable insights.

---

## Key Design Decisions

**Workflow static data for deduplication** — Rather than maintaining a separate "processed files" table, file IDs are stored in n8n's built-in workflow static data. This avoids an extra database dependency and keeps the pipeline self-contained.

**Sheets as a staging layer** — Google Sheets acts as a durable, human-inspectable staging area between OCR extraction and PostgreSQL. This allows manual review and correction of extracted data before it reaches the database.

**Sub-workflow for SQL tool** — The SQL execution is extracted into Workflow 04 (a dedicated sub-workflow) rather than inline in the agent. This separation enables the SQL tool to be called by any future agent workflow and makes testing and debugging easier.

**GPT-4o for both OCR and agent** — GPT-4o's vision capability handles the OCR step (reading rupee symbols, tabular incentive structures from screenshots), while GPT-4o's reasoning capability powers the analytics agent. The two uses are intentionally separate workflows to decouple data ingestion latency from query latency.

**Pre-aggregated view** — `surge_analytics` pre-computes `max_incentive`, `avg_incentive`, and `max_potential_earning` as derived columns. This simplifies the SQL that the AI agent generates (no GROUP BY aggregations needed for common queries) and reduces the risk of incorrect aggregate SQL.
