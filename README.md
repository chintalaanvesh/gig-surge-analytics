# Gig Surge Analytics

> End-to-end pipeline that turns ephemeral delivery surge screenshots into a queryable database — with a conversational AI agent so riders can ask earnings questions in plain English.

![n8n](https://img.shields.io/badge/n8n-EA4B71?logo=n8n&logoColor=white&style=flat-square)
![OpenAI GPT-4o](https://img.shields.io/badge/GPT--4o_Vision-412991?logo=openai&logoColor=white&style=flat-square)
![PostgreSQL](https://img.shields.io/badge/PostgreSQL_13%2B-336791?logo=postgresql&logoColor=white&style=flat-square)
![Google Sheets](https://img.shields.io/badge/Google_Sheets-34A853?logo=googlesheets&logoColor=white&style=flat-square)

---

## Problem Statement

Quick-commerce delivery platforms publish surge incentive schedules — screenshots showing time-boxed windows where riders can earn bonus pay. These incentive structures come in two flavors: **milestone surges** (earn a lump-sum bonus if your daily earnings cross a rupee threshold) and **per-order surges** (earn extra per delivery during the window). Riders often struggle to decode which stores offer the best incentives at a given time, and historical surge data is ephemeral — once the window closes, the data is gone.

This system solves that problem by automatically capturing surge data from screenshots, structuring it in a queryable database, and making it accessible via a conversational AI agent.

---

## Solution Overview

The system automates the full pipeline from raw screenshot to queryable insight:

1. **Ingest** — Screenshots uploaded to Google Drive are automatically detected, downloaded, and sent to GPT-4o Vision for OCR.
2. **Extract** — Surge card text is parsed into structured records (store, time window, targets, incentives) and staged in Google Sheets.
3. **Sync** — A scheduled workflow upserts Sheets rows into PostgreSQL, maintaining a clean, deduplicated store of historical surge data.
4. **Query** — A GPT-4o agent with a detailed schema prompt lets riders ask natural language questions and get SQL-backed answers.

---

## Architecture Diagram

```mermaid
flowchart TD
    A[Google Drive\nSurge Screenshots] -->|Schedule: 15 min| B[Workflow 01\nImage Extraction Pipeline]
    B -->|GPT-4o Vision OCR| C[Parse Surge Cards\nmilestone / per_order]
    C --> D[Google Sheets\nStaging Table]
    D -->|Schedule: 30 min| E[Workflow 02\nSheets → PostgreSQL Sync]
    E -->|Upsert ON CONFLICT| F[(PostgreSQL\nsurge_data table\nsurge_analytics view)]
    G[Rider Question\nvia Chat] -->|On-demand| H[Workflow 03\nAnalytics Agent\nGPT-4o + Memory]
    H -->|tool call| I[Workflow 04\nSQL Tool Sub-workflow]
    I -->|SELECT query| F
    F -->|JSON rows| I
    I -->|result| H
    H -->|Plain English Answer| G
```

## Workflow Canvas

**Image Extraction Pipeline** (Workflow 01 + 02)

![Zepto Image Extraction — n8n Workflow](assets/image-extraction-workflow.png)

**Analytics Agent + SQL Sub-workflow** (Workflow 03 + 04)

![Zepto Analytics Agent — n8n Workflow](assets/analytics-agent-workflow.png)

---

## Workflow Breakdown

| # | Workflow | Trigger | Purpose | Key Nodes |
|---|----------|---------|---------|-----------|
| 01 | Image Extraction Pipeline | Schedule (15 min) | Polls Drive, OCRs screenshots, parses surge cards, appends to Sheets | GPT-4o Vision, splitInBatches, googleDrive, googleSheets |
| 02 | Sheets → PostgreSQL Sync | Schedule (30 min) | Reads Sheets rows, normalizes data types, upserts to Postgres | googleSheets, Code (JS transform), postgres |
| 03 | Analytics Agent | Chat Trigger (on-demand) | GPT-4o agent with schema context answers rider questions via SQL | chatTrigger, agent, lmChatOpenAi, memoryBufferWindow, toolWorkflow |
| 04 | SQL Tool (sub-workflow) | Called by Workflow 03 | Executes SELECT query, returns JSON rows to agent | executeWorkflowTrigger, postgres, code |

---

## Data Model

### Table: `surge_data`

Primary store for extracted surge records. One row per unique surge slot.

| Column | Type | Description |
|--------|------|-------------|
| `store` | TEXT | Store identifier from screenshot filename (e.g. `ES180`) |
| `start_date` | TEXT | Surge window start date (e.g. `17 Mar 2026`) |
| `start_time` | TEXT | Surge window start time (e.g. `10:00 am`) |
| `end_date` | TEXT | Surge window end date |
| `end_time` | TEXT | Surge window end time |
| `day` | TEXT | Day of week (Monday–Sunday) |
| `time_of_day` | TEXT | Time band (Morning / Afternoon / Evening / Night) |
| `surge_type` | TEXT | `milestone` or `per_order` |
| `target1`–`target6` | INTEGER | Rupee earning thresholds for milestone tiers (NULL for per_order) |
| `incentive1`–`incentive6` | INTEGER | Bonus rupees for each milestone tier (NULL for per_order) |
| `bonus_per_order` | INTEGER | Extra rupees per delivery for per_order surges (NULL for milestone) |
| `synced_at` | TIMESTAMPTZ | Last upsert timestamp |

**Primary key:** `(store, start_date, start_time)`

### View: `surge_analytics`

Pre-aggregated view adding computed columns. One row per surge slot.

| Added Column | Description |
|-------------|-------------|
| `max_incentive` | Highest milestone bonus achievable (`GREATEST(incentive1..6)`) |
| `avg_incentive` | Average bonus across non-null tiers |
| `max_potential_earning` | `target6 + incentive6` — total earnings if top tier is hit |
| `effective_bonus` | Alias for `bonus_per_order` (consistent naming across surge types) |

> **Important:** Do not add `GROUP BY` when querying `surge_analytics`. These columns are already scalar values per row; aggregating them causes a PostgreSQL error.

---

## Surge Economics

### Milestone Surge

The rider earns a **lump-sum bonus** if their total daily earnings (base pay + per-order bonuses) cross a rupee threshold:

- **Target** = the earning threshold in rupees (e.g. Rs. 500)
- **Incentive** = the bonus paid when that threshold is reached (e.g. Rs. 80)
- Only the **highest tier hit** pays out — hitting Tier 3 does **not** also pay Tier 1 and 2
- Best strategy: aim for the highest available tier (`target6`/`incentive6`)

Example: `target3 = 400, incentive3 = 60` → if the rider earns Rs. 400 in the day, they get Rs. 60 extra.

### Per-Order Surge

The rider earns a **flat bonus per delivery** during the surge window:

- **bonus_per_order** = extra rupees added to every order completed during the window
- No threshold — every order earns the bonus
- Multiple active per-order surges stack (platform-dependent)

Example: `bonus_per_order = 15` → every delivery during the surge window pays Rs. 15 extra.

---

## Setup Guide

### Prerequisites

- [n8n](https://n8n.io) instance (self-hosted or cloud) — v1.0+
- PostgreSQL 13+ database
- Google Cloud project with Drive API and Sheets API enabled
- OpenAI API key with access to `gpt-4o`

### Credentials Required

Create the following credentials in your n8n instance before importing workflows:

| Credential Name | Type | Used By |
|----------------|------|---------|
| `google-drive-oauth` | Google Drive OAuth2 | Workflows 01 |
| `google-sheets-oauth` | Google Sheets OAuth2 | Workflows 01, 02 |
| `openai-api` | OpenAI API | Workflows 01, 03 |
| `postgres-db` | PostgreSQL | Workflows 02, 04 |

### Step 1 — Database Setup

```bash
psql -U your_user -d your_database -f schema/setup.sql
```

This creates the `surge_data` table, `surge_analytics` view, and all indexes.

### Step 2 — Google Sheets Setup

Create a Google Sheet with a sheet named `Sheet1` and the following column headers in Row 1:

```
Store | StartDate | StartTime | EndDate | EndTime | Day | TimeOfDay | SurgeType |
Target1 | Target2 | Target3 | Target4 | Target5 | Target6 |
Incentive1 | Incentive2 | Incentive3 | Incentive4 | Incentive5 | Incentive6 |
Bonus per order
```

Note your Sheet ID from the URL: `https://docs.google.com/spreadsheets/d/YOUR_SHEET_ID/edit`

### Step 3 — Import Workflows

Import workflows in this order (important — the SQL tool sub-workflow must be imported before the agent):

1. `workflows/04_sql_tool.json`
2. `workflows/01_image_extraction_pipeline.json`
3. `workflows/02_sheets_to_postgres_sync.json`
4. `workflows/03_analytics_agent.json`

In n8n: **Workflows → Import from file**

### Step 4 — Configure Placeholders

After importing, update the following in each workflow:

**Workflow 01 (Image Extraction Pipeline):**
- `List Drive Files` node → update the folder ID in the query string to your Drive folder ID
- `Append row in sheet` + `Append row in sheet1` nodes → set the Document ID to your Sheet ID

**Workflow 02 (Sheets → PostgreSQL Sync):**
- `Get Sheet Rows` node → set the Document ID to your Sheet ID

**Workflow 03 (Analytics Agent):**
- `query_database` tool node → set the Workflow ID to the imported ID of Workflow 04

### Step 5 — Activate

Activate Workflows 01, 02, and 03. Workflow 04 is a sub-workflow and does not need to be activated.

---

## Example Queries

The analytics agent understands natural language questions. Here are examples:

| Question | What the Agent Does |
|----------|---------------------|
| "Which store has the best milestone bonus right now?" | Queries `surge_analytics` for the highest `max_incentive`, returns store + bonus amount |
| "What does ES180 pay for evening deliveries on weekdays?" | Filters by store, day != weekend, time_of_day = Evening |
| "How much extra can I earn per order at ES12 today?" | Looks up `per_order` rows for ES12, returns `bonus_per_order` |
| "Which stores have a surge this Monday morning?" | Filters by day = Monday, time_of_day = Morning |
| "What's the minimum I need to earn to hit the top milestone tier at ES180?" | Returns `target6` for ES180's milestone rows |
| "Compare all stores by their maximum achievable milestone bonus" | Selects all stores from `surge_analytics` ordered by `max_incentive DESC` |

---

## Tech Stack

| Component | Technology |
|-----------|------------|
| Automation runtime | [n8n](https://n8n.io) |
| OCR / Vision | OpenAI GPT-4o (`gpt-4o`) |
| AI Agent LLM | OpenAI GPT-4o (`gpt-4o`) |
| Database | PostgreSQL 13+ |
| Staging / inspection | Google Sheets |
| File source | Google Drive |

---

## Repository Structure

```
gig-surge-analytics/
├── README.md                          ← This file
├── .gitignore
├── workflows/
│   ├── 01_image_extraction_pipeline.json   ← Schedule → Drive → GPT-4o OCR → Sheets
│   ├── 02_sheets_to_postgres_sync.json     ← Schedule → Sheets → PostgreSQL upsert
│   ├── 03_analytics_agent.json             ← Chat → GPT-4o Agent → SQL
│   └── 04_sql_tool.json                    ← Sub-workflow: execute SQL, return JSON
├── schema/
│   └── setup.sql                           ← CREATE TABLE + VIEW + indexes
└── docs/
    └── architecture.md                     ← Flow diagram + node breakdown
```

---

## License

MIT License. See [LICENSE](LICENSE) for details.
