# Digination ECM — Apache JMeter Performance Testing Suite

Production-ready performance testing framework built on **Apache JMeter 5.6.3**, tailored for **Digination ECM** (`https://74.162.147.4`, Alfresco Content Services 25.2 + `digination-acs-platform`) with **HTML Dashboard Reports**, **SLA quality gates**, **InfluxDB + Grafana + Prometheus monitoring**, and **GitHub Actions CI/CD**.

---

## Digination ECM Test Suites (`tests/digination/`)

| Suite Shortcut | Test Plan File | Coverage |
| --- | --- | --- |
| `digination-browse` | `tests/digination/digination-ecm-browse.jmx` | OTP Login + Alfresco Ticket correlation + Session Bootstrap + My Files root & dynamic subfolder drill-down + My Workspace + Starred + Trash |
| `digination-upload` | `tests/digination/digination-ecm-upload-download.jmx` | `setUp` isolated `_PerfRun` folder → Create VU folder → Multipart PDF Upload (`100KB` / `1MB`) → Binary Download (+ size assertion) → Permanent Delete (`?permanent=true`) per iteration & `tearDown` |
| `digination-admin` | `tests/digination/digination-admin-load.jmx` | Site Admin (Users Query, Security Profiles, Permission Catalog, Identity Sync, Web Compliance, Members) + Super Admin (Clients, Client Audit Log) |
| `digination-doctypes` | `tests/digination/digination-document-types.jmx` | Settings → Document Types: GET list & CMM aspects/details → CREATE Document Type + Read-after-Write GET → UPDATE settings → CREATE/GET/HARD-DELETE CMM Metadata Aspect & Property → Deactivate & Permanent Node Cleanup |
| `digination-full` | `tests/digination/digination-full-suite.jmx` | Combined Mixed Workload running Browse, Upload/Download/Cleanup, and Admin personas concurrently |

*(Generic template plans for `rest`, `graphql`, `web`, and `webdriver` are also included under `tests/api/` and `tests/web/`.)*

---

## Load Profiles (`config/profiles/`)

| Profile | Browse VUs (`threads`) | Upload VUs (`upload.threads`) | Admin VUs (`admin.threads`) | Ramp-up | Duration |
| --- | ---: | ---: | ---: | ---: | ---: |
| `smoke` | 5 | 2 | 1 | 10s | 60s |
| `load` | 50 | 15 | 5 | 60s | 300s (5m) |
| `stress` | 150 | 40 | 15 | 120s | 600s (10m) |
| `soak` | 40 | — | — | 120s | 3600s (1h) |
| `spike` | 150 | — | — | 10s | 180s (3m) |

---

## Quick Start (Windows)

### 1. Install Apache JMeter Locally (One Command)
```powershell
cd C:\Users\EBE\.gemini\antigravity\scratch\jmeter-performance-suite
.\scripts\setup-jmeter.ps1
```

### 2. Run Digination ECM Smoke Tests (5 VUs)
```powershell
# 1) Login, Bootstrap & My Files Browsing
.\scripts\run-test.ps1 -Suite digination-browse -Env digination -Profile smoke -OpenReport

# 2) Document Upload (100KB PDF), Download & Auto-Cleanup
.\scripts\run-test.ps1 -Suite digination-upload -Env digination -Profile smoke -OpenReport

# 2b) Test with 1MB PDF instead of 100KB
.\scripts\run-test.ps1 -Suite digination-upload -Env digination -Profile smoke -UploadFile sample-1mb.pdf -OpenReport

# 3) Site Admin & Super Admin (includes Client Audit bottleneck test)
.\scripts\run-test.ps1 -Suite digination-admin -Env digination -Profile smoke -OpenReport

# 3b) Compare Client Audit with maxItems=50 pagination fix
.\scripts\run-test.ps1 -Suite digination-admin -Env digination -Profile smoke -AuditMaxItems 50 -OpenReport

# 4) Full Mixed Workload (Browse + Upload/Download + Admin concurrently)
.\scripts\run-test.ps1 -Suite digination-full -Env digination -Profile load -OpenReport
```

### 3. Open Any Test Plan in JMeter GUI (For Editing/Debugging Only)
```powershell
.\scripts\run-test.ps1 -Suite digination-browse -Env digination -Gui
```

---

## Live Monitoring (InfluxDB + Grafana + Prometheus)

Requires Docker Desktop:
```powershell
Copy-Item .env.example .env
docker compose -f monitoring/docker-compose.yml up -d
```
- **Grafana:** `http://localhost:3000` (`admin` / `adminpassword123`) — **JMeter Live Performance Dashboard** is pre-loaded.
- Run with live telemetry enabled:
  ```powershell
  .\scripts\run-test.ps1 -Suite digination-full -Env digination -Profile load -EnableMonitoring
  ```

---

## Adding More Test Accounts Later

Edit `data/digination-users.csv` to add non-OTP test accounts (`username,password,siteId`) — JMeter automatically distributes accounts across Virtual Users.
