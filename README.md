# Customer Win-Back Automation (SQL · Google Sheets · Apps Script · CRM)

An end-to-end, fully automatic customer win-back system for a multi-outlet restaurant chain:

1. **Bucket** every customer from POS data into **VIP, Loyal, Regular, Inactive, Dormant**, reassigned daily in SQL.
2. **Export** results from the POS database straight into **Google Sheets** with Apps Script (JDBC): one-click refresh or a daily trigger.
3. **Move Inactive + Dormant customers to the CRM** call list for the calling team.
4. **Track actual re-entry** after the call with SQL: did they order again, how fast, and how much.
5. **Report** win-back results and a **VIP attention list**: high-value customers who are slipping or lost, and whether we won them back.

No manual exports, no copy-paste. Table and column names are generic; map them to your POS schema.

---

## 🎯 Business Problem

- Marketing sends the same offer to everyone, and nobody knows who has stopped coming.
- Lapsed customers are found late, from manual Excel exports.
- The calling team makes calls, but nobody checks whether the customer actually came back.
- High-value (VIP) customers drift away without anyone noticing.

## 🔁 How It Works

```mermaid
flowchart LR
    POS[("POS database<br/>customers, orders")] -->|SQL views| BKT["Bucket engine<br/>VIP · Loyal · Regular · Inactive · Dormant"]
    BKT -->|daily snapshot| HIST[("bucket_history")]
    BKT -->|Inactive + Dormant| CALL[("crm_call_list")]
    CALL -->|webhook / call sheet| CRM["CRM · calling team"]
    CRM -->|call outcome| GS["Google Sheets"]
    GS -->|sync back| CALL
    POS -->|orders after call date| TRK["Win-back tracking"]
    CALL --> TRK
    TRK --> REP["Win-back report"]
    HIST --> VIP["VIP attention list"]
    TRK --> VIP
    BKT -->|Apps Script JDBC| GS
    REP --> GS
    VIP --> GS
```

### Daily run (automatic)

| When | What happens | Where |
|---|---|---|
| 7:00 AM, step 1 | Save the calling team's latest call outcomes into SQL | Apps Script → crm_call_list |
| 7:00 AM, step 2 | Recalculate buckets and store today's snapshot | SQL → bucket_history |
| 7:00 AM, step 3 | Add new Inactive / Dormant customers to the call list (skips anyone pushed in the last 30 days) | SQL → crm_call_list |
| 7:00 AM, step 4 | Send new leads to the CRM | Apps Script → CRM webhook |
| 7:00 AM, step 5 | Refresh every sheet tab | SQL → Google Sheets |
| Every hour | Sync call outcomes from the sheet back to SQL | Apps Script |
| Monday 9:00 AM | Email the VIP attention list to outlet managers | Apps Script → Gmail |

The **Win-Back ▸ Refresh all** menu in the sheet runs steps 1–5 on demand.

## 🪣 Customer Buckets

Rules are checked top to bottom; the first match wins.

| Bucket | Rule | Action |
|---|---|---|
| Dormant | No order in **180+ days** | CRM call with a comeback offer |
| Inactive | Last order **91–180 days** ago | CRM call with a reminder + offer |
| VIP | Active (ordered in last 90 days) and **top 10%** by last-12-month spend | Protect: perks, manager check-in |
| Loyal | Active and **6+ orders** in the last 12 months | Upsell combos, membership |
| Regular | All other active customers | Visit-based offers |

Recency is checked first, so a VIP who stops ordering moves to Inactive or Dormant. The daily snapshot remembers they were VIP, which puts them on the VIP attention list.

Buckets are **reassigned every day**. A customer who comes back after a call moves out of Inactive / Dormant on the next refresh, and the move shows up in Bucket_Movement.

## 🗄️ SQL (MySQL 8)

Two schemas: **pos** (read-only POS tables: customers, orders) and **winback** (tables and views created by this project).

### 1. Customer metrics and buckets

```sql
CREATE OR REPLACE VIEW winback.vw_customer_metrics AS
SELECT
    c.customer_id,
    c.customer_name,
    c.mobile,
    c.home_outlet,
    MAX(o.order_date)                                  AS last_order_date,
    DATEDIFF(CURDATE(), MAX(o.order_date))             AS days_since_last_order,
    SUM(o.order_date >= CURDATE() - INTERVAL 365 DAY)  AS orders_12m,
    SUM(CASE WHEN o.order_date >= CURDATE() - INTERVAL 365 DAY
             THEN o.bill_amount ELSE 0 END)            AS spend_12m,
    SUM(o.bill_amount)                                 AS lifetime_spend
FROM pos.customers c
JOIN pos.orders o ON o.customer_id = c.customer_id
GROUP BY c.customer_id, c.customer_name, c.mobile, c.home_outlet;

CREATE OR REPLACE VIEW winback.vw_customer_bucket AS
WITH ranked AS (
    SELECT m.*,
           PERCENT_RANK() OVER (ORDER BY m.spend_12m) AS spend_rank
    FROM winback.vw_customer_metrics m
)
SELECT
    customer_id, customer_name, mobile, home_outlet,
    last_order_date, days_since_last_order, orders_12m, spend_12m, lifetime_spend,
    CASE
        WHEN days_since_last_order > 180 THEN 'Dormant'
        WHEN days_since_last_order > 90  THEN 'Inactive'
        WHEN spend_rank >= 0.90          THEN 'VIP'
        WHEN orders_12m >= 6             THEN 'Loyal'
        ELSE 'Regular'
    END AS bucket
FROM ranked;
```

### 2. Daily snapshot and bucket movement

```sql
CREATE TABLE IF NOT EXISTS winback.bucket_history (
    snapshot_date         DATE        NOT NULL,
    customer_id           INT         NOT NULL,
    bucket                VARCHAR(20) NOT NULL,
    days_since_last_order INT,
    spend_12m             DECIMAL(12,2),
    PRIMARY KEY (snapshot_date, customer_id)
);

-- Who changed bucket since the previous snapshot
CREATE OR REPLACE VIEW winback.vw_bucket_movement AS
WITH d AS (
    SELECT MAX(snapshot_date) AS cur,
           (SELECT MAX(snapshot_date) FROM winback.bucket_history
            WHERE snapshot_date < (SELECT MAX(snapshot_date) FROM winback.bucket_history)) AS prev
    FROM winback.bucket_history
)
SELECT c.customer_id, p.bucket AS previous_bucket, c.bucket AS current_bucket, d.cur AS snapshot_date
FROM d
JOIN winback.bucket_history c      ON c.snapshot_date = d.cur
LEFT JOIN winback.bucket_history p ON p.snapshot_date = d.prev AND p.customer_id = c.customer_id
WHERE p.bucket IS NULL OR p.bucket <> c.bucket;
```

### 3. CRM call list

```sql
CREATE TABLE IF NOT EXISTS winback.crm_call_list (
    call_id        INT AUTO_INCREMENT PRIMARY KEY,
    customer_id    INT         NOT NULL,
    bucket_at_push VARCHAR(20) NOT NULL,
    was_vip        TINYINT     NOT NULL DEFAULT 0,  -- VIP in any snapshot in the last 180 days
    pushed_on      DATE        NOT NULL,
    crm_synced     TINYINT     NOT NULL DEFAULT 0,
    assigned_to    VARCHAR(50),
    call_date      DATE,
    call_outcome   VARCHAR(30),                     -- Connected / Not reachable / Not interested / Wrong number
    remarks        VARCHAR(255),
    INDEX (customer_id),
    INDEX (pushed_on)
);
```

### 4. Daily procedure: snapshot + move Inactive / Dormant to CRM

```sql
DROP PROCEDURE IF EXISTS winback.sp_daily_refresh;
DELIMITER //
CREATE PROCEDURE winback.sp_daily_refresh()
BEGIN
    -- Today's bucket snapshot (safe to re-run on the same day)
    REPLACE INTO winback.bucket_history
    SELECT CURDATE(), customer_id, bucket, days_since_last_order, spend_12m
    FROM winback.vw_customer_bucket;

    -- New Inactive + Dormant customers -> CRM call list
    -- (skips anyone already pushed in the last 30 days)
    INSERT INTO winback.crm_call_list (customer_id, bucket_at_push, was_vip, pushed_on)
    SELECT b.customer_id,
           b.bucket,
           EXISTS (SELECT 1 FROM winback.bucket_history h
                   WHERE h.customer_id = b.customer_id
                     AND h.bucket = 'VIP'
                     AND h.snapshot_date >= CURDATE() - INTERVAL 180 DAY),
           CURDATE()
    FROM winback.vw_customer_bucket b
    WHERE b.bucket IN ('Inactive', 'Dormant')
      AND NOT EXISTS (SELECT 1 FROM winback.crm_call_list l
                      WHERE l.customer_id = b.customer_id
                        AND l.pushed_on >= CURDATE() - INTERVAL 30 DAY);
END //
DELIMITER ;
```

### 5. Track actual re-entry after the call

A customer counts as **won back** if they place any order within **60 days after the call date**. Customers who order before anyone calls them are tracked separately, so the call's effect is not overstated.

```sql
CREATE OR REPLACE VIEW winback.vw_winback_tracking AS
SELECT
    l.call_id, l.customer_id, l.bucket_at_push, l.was_vip, l.pushed_on,
    l.assigned_to, l.call_date, l.call_outcome,
    MIN(o.order_date)                                                AS first_order_after,
    DATEDIFF(MIN(o.order_date), COALESCE(l.call_date, l.pushed_on)) AS days_to_return,
    COUNT(o.order_id)                                                AS orders_after,
    COALESCE(SUM(o.bill_amount), 0)                                  AS revenue_recovered,
    CASE
        WHEN l.call_date IS NULL AND COUNT(o.order_id) > 0 THEN 'Returned before call'
        WHEN l.call_date IS NULL                           THEN 'Not called yet'
        WHEN COUNT(o.order_id) > 0                         THEN 'Won back'
        WHEN DATEDIFF(CURDATE(), l.call_date) <= 60        THEN 'Waiting'
        ELSE 'Not returned'
    END AS winback_status
FROM winback.crm_call_list l
LEFT JOIN pos.orders o
       ON o.customer_id = l.customer_id
      AND o.order_date >  COALESCE(l.call_date, l.pushed_on)
      AND o.order_date <= COALESCE(l.call_date, l.pushed_on) + INTERVAL 60 DAY
GROUP BY l.call_id;
```

### 6. Win-back report

```sql
CREATE OR REPLACE VIEW winback.vw_winback_report AS
SELECT
    IF(GROUPING(bucket_at_push), 'All', bucket_at_push)             AS bucket,
    COUNT(*)                                                        AS pushed_to_crm,
    SUM(call_date IS NOT NULL)                                      AS called,
    SUM(call_outcome = 'Connected')                                 AS connected,
    SUM(winback_status = 'Won back')                                AS won_back,
    ROUND(100 * SUM(winback_status = 'Won back')
              / NULLIF(SUM(call_date IS NOT NULL), 0), 1)           AS winback_rate_pct,
    SUM(winback_status = 'Returned before call')                    AS returned_before_call,
    ROUND(AVG(CASE WHEN winback_status = 'Won back'
                   THEN days_to_return END), 1)                     AS avg_days_to_return,
    SUM(CASE WHEN winback_status = 'Won back'
             THEN revenue_recovered ELSE 0 END)                     AS revenue_recovered
FROM winback.vw_winback_tracking
GROUP BY bucket_at_push WITH ROLLUP;
```

Group by **assigned_to** instead for a caller-wise report.

### 7. VIP attention list

Customers who were **VIP at any point in the last 180 days** and now need action, plus the VIPs already won back.

```sql
CREATE OR REPLACE VIEW winback.vw_vip_attention AS
WITH vip_recent AS (
    SELECT customer_id, MAX(snapshot_date) AS last_seen_as_vip
    FROM winback.bucket_history
    WHERE bucket = 'VIP' AND snapshot_date >= CURDATE() - INTERVAL 180 DAY
    GROUP BY customer_id
),
last_call AS (
    SELECT t.*, ROW_NUMBER() OVER (PARTITION BY customer_id ORDER BY call_id DESC) AS rn
    FROM winback.vw_winback_tracking t
)
SELECT
    b.customer_id, b.customer_name, b.mobile, b.home_outlet,
    b.bucket AS current_bucket, b.days_since_last_order, b.spend_12m, b.lifetime_spend,
    v.last_seen_as_vip,
    lc.call_date, lc.call_outcome, lc.winback_status, lc.revenue_recovered,
    CASE
        WHEN lc.winback_status = 'Won back'      THEN 'Won back'
        WHEN b.bucket IN ('Inactive', 'Dormant') THEN 'Lost VIP - manager to call'
        WHEN b.days_since_last_order > 45        THEN 'Slipping - check in'
    END AS attention_reason
FROM winback.vw_customer_bucket b
JOIN vip_recent v      ON v.customer_id = b.customer_id
LEFT JOIN last_call lc ON lc.customer_id = b.customer_id AND lc.rn = 1
WHERE lc.winback_status = 'Won back'
   OR b.bucket IN ('Inactive', 'Dormant')
   OR b.days_since_last_order > 45;
```

## 📊 Google Sheets + Apps Script

### Sheet tabs

| Tab | Source | Used by |
|---|---|---|
| Customer_Buckets | vw_customer_bucket | Marketing |
| Bucket_Movement | vw_bucket_movement | MIS |
| CRM_Call_List | crm_call_list (callers fill assigned_to, call_date, call_outcome, remarks) | Calling team |
| WinBack_Tracking | vw_winback_tracking | MIS |
| WinBack_Report | vw_winback_report | Management |
| VIP_Attention | vw_vip_attention | Outlet managers |
| Refresh_Log | Time and status of every refresh | MIS |

Optional: connect Looker Studio to these tabs for a dashboard.

### Setup (one time)

1. Create a MySQL user with SELECT on **pos** and full access on **winback**, then run the SQL above once.
2. Allow Google Apps Script's IP ranges on the database firewall (JDBC connects from Google's servers).
3. In the Google Sheet open **Extensions ▸ Apps Script** and paste the code below.
4. In **Project Settings ▸ Script properties** add DB_URL (e.g. jdbc:mysql://host:3306/winback), DB_USER, DB_PASS, MANAGER_EMAILS and, if your CRM has an API or an n8n webhook, CRM_WEBHOOK_URL. Credentials never go in the code.
5. Reload the sheet and click **Win-Back ▸ Install daily automation**. From then on everything runs by itself.

### Code.gs

```javascript
/**
 * Customer Win-Back automation
 * POS (MySQL) -> Google Sheets -> CRM -> back to SQL
 */
const PROPS = PropertiesService.getScriptProperties();

// Sheet tab -> query
const EXPORTS = [
  ['Customer_Buckets', 'SELECT * FROM winback.vw_customer_bucket ORDER BY spend_12m DESC'],
  ['Bucket_Movement',  'SELECT * FROM winback.vw_bucket_movement'],
  ['CRM_Call_List',
   'SELECT l.call_id, l.customer_id, b.customer_name, b.mobile, b.home_outlet, l.bucket_at_push, ' +
   'l.was_vip, l.pushed_on, l.assigned_to, l.call_date, l.call_outcome, l.remarks ' +
   'FROM winback.crm_call_list l JOIN winback.vw_customer_bucket b USING (customer_id) ' +
   'WHERE l.pushed_on >= CURDATE() - INTERVAL 90 DAY ORDER BY l.was_vip DESC, l.call_id'],
  ['WinBack_Tracking', 'SELECT * FROM winback.vw_winback_tracking'],
  ['WinBack_Report',   'SELECT * FROM winback.vw_winback_report'],
  ['VIP_Attention',    'SELECT * FROM winback.vw_vip_attention ORDER BY lifetime_spend DESC']
];

function onOpen() {
  SpreadsheetApp.getUi().createMenu('Win-Back')
    .addItem('Refresh all', 'refreshAll')
    .addItem('Sync call outcomes to SQL', 'syncCallOutcomes')
    .addItem('Install daily automation', 'installTriggers')
    .addToUi();
}

function getConn_() {
  return Jdbc.getConnection(PROPS.getProperty('DB_URL'),
                            PROPS.getProperty('DB_USER'),
                            PROPS.getProperty('DB_PASS'));
}

/** One click or daily trigger: full refresh */
function refreshAll() {
  const lock = LockService.getScriptLock();
  lock.waitLock(30000);
  const started = new Date();
  const conn = getConn_();
  try {
    syncCallOutcomes_(conn);                                        // 1. save caller updates
    conn.prepareCall('CALL winback.sp_daily_refresh()').execute();  // 2-3. buckets, snapshot, call list
    pushToCrm_(conn);                                               // 4. new leads -> CRM
    EXPORTS.forEach(function (e) { writeQuery_(conn, e[0], e[1]); }); // 5. refresh tabs
    log_(started, 'OK');
  } catch (err) {
    log_(started, 'FAILED: ' + err.message);
    throw err;
  } finally {
    conn.close();
    lock.releaseLock();
  }
}

/** Hourly trigger: save call outcomes typed by the calling team */
function syncCallOutcomes() {
  const lock = LockService.getScriptLock();
  lock.waitLock(30000);
  const conn = getConn_();
  try { syncCallOutcomes_(conn); } finally { conn.close(); lock.releaseLock(); }
}

function writeQuery_(conn, sheetName, sql) {
  const ss = SpreadsheetApp.getActive();
  const sh = ss.getSheetByName(sheetName) || ss.insertSheet(sheetName);
  const rs = conn.createStatement().executeQuery(sql);
  const meta = rs.getMetaData();
  const n = meta.getColumnCount();
  const rows = [[]];
  for (let i = 1; i <= n; i++) rows[0].push(meta.getColumnLabel(i));
  while (rs.next()) {
    const row = [];
    for (let i = 1; i <= n; i++) {
      const v = rs.getString(i);
      row.push(v === null ? '' : v);
    }
    rows.push(row);
  }
  rs.close();
  sh.clearContents();
  sh.getRange(1, 1, rows.length, n).setValues(rows);
  sh.setFrozenRows(1);
}

function syncCallOutcomes_(conn) {
  const sh = SpreadsheetApp.getActive().getSheetByName('CRM_Call_List');
  if (!sh || sh.getLastRow() < 2) return;
  const data = sh.getDataRange().getValues();
  const head = data.shift();
  const c = function (name) { return head.indexOf(name); };
  const tz = Session.getScriptTimeZone();
  const ps = conn.prepareStatement(
    'UPDATE winback.crm_call_list ' +
    'SET assigned_to = ?, call_date = ?, call_outcome = ?, remarks = ? WHERE call_id = ?');
  data.forEach(function (r) {
    if (!r[c('call_id')]) return;
    const d = r[c('call_date')];
    ps.setString(1, r[c('assigned_to')] || null);
    ps.setString(2, d instanceof Date ? Utilities.formatDate(d, tz, 'yyyy-MM-dd') : (d || null));
    ps.setString(3, r[c('call_outcome')] || null);
    ps.setString(4, r[c('remarks')] || null);
    ps.setInt(5, Number(r[c('call_id')]));
    ps.addBatch();
  });
  ps.executeBatch();
  ps.close();
}

function pushToCrm_(conn) {
  const url = PROPS.getProperty('CRM_WEBHOOK_URL');
  if (!url) return; // no CRM API: the calling team works from the CRM_Call_List tab
  const rs = conn.createStatement().executeQuery(
    'SELECT l.call_id, l.customer_id, b.customer_name, b.mobile, b.home_outlet, ' +
    'l.bucket_at_push, l.was_vip ' +
    'FROM winback.crm_call_list l JOIN winback.vw_customer_bucket b USING (customer_id) ' +
    'WHERE l.crm_synced = 0');
  const leads = [];
  while (rs.next()) {
    leads.push({
      call_id: rs.getInt(1), customer_id: rs.getInt(2), name: rs.getString(3),
      mobile: rs.getString(4), outlet: rs.getString(5), bucket: rs.getString(6),
      vip: rs.getInt(7) === 1
    });
  }
  rs.close();
  if (!leads.length) return;
  UrlFetchApp.fetch(url, { method: 'post', contentType: 'application/json',
                           payload: JSON.stringify({ leads: leads }) });
  const ids = leads.map(function (l) { return l.call_id; }).join(',');
  conn.createStatement().executeUpdate(
    'UPDATE winback.crm_call_list SET crm_synced = 1 WHERE call_id IN (' + ids + ')');
}

/** Weekly trigger: email the VIP attention list to outlet managers */
function emailVipAttention() {
  const sh = SpreadsheetApp.getActive().getSheetByName('VIP_Attention');
  if (!sh || sh.getLastRow() < 2) return;
  const data = sh.getDataRange().getDisplayValues();
  const head = data[0];
  const reason = head.indexOf('attention_reason');
  const open = data.slice(1).filter(function (r) { return r[reason] !== 'Won back'; });
  if (!open.length) return;
  const html = '<p>VIP customers who need attention: ' + open.length + '</p>' +
    '<table border="1" cellpadding="4">' +
    [head].concat(open).map(function (r) {
      return '<tr><td>' + r.join('</td><td>') + '</td></tr>';
    }).join('') + '</table>';
  MailApp.sendEmail({ to: PROPS.getProperty('MANAGER_EMAILS'),
                      subject: 'VIP attention list - ' + open.length + ' customers',
                      htmlBody: html });
}

function installTriggers() {
  ScriptApp.getProjectTriggers().forEach(function (t) { ScriptApp.deleteTrigger(t); });
  ScriptApp.newTrigger('refreshAll').timeBased().everyDays(1).atHour(7).create();
  ScriptApp.newTrigger('syncCallOutcomes').timeBased().everyHours(1).create();
  ScriptApp.newTrigger('emailVipAttention').timeBased()
    .onWeekDay(ScriptApp.WeekDay.MONDAY).atHour(9).create();
  SpreadsheetApp.getActive().toast('Daily automation installed');
}

function log_(started, status) {
  const ss = SpreadsheetApp.getActive();
  const sh = ss.getSheetByName('Refresh_Log') || ss.insertSheet('Refresh_Log');
  if (sh.getLastRow() === 0) sh.appendRow(['started', 'seconds', 'status']);
  sh.appendRow([started, (new Date() - started) / 1000, status]);
}
```

## 📈 What Management Gets

- **Win-back rate** by bucket (Inactive vs Dormant) and by caller
- **Revenue recovered** from won-back customers within 60 days of the call
- **Average days to return** after a call
- **Returned before call** count, so natural returns are not credited to the calling team
- **VIP attention list**: lost VIPs (manager to call), slipping VIPs (check in), and VIPs won back
- **Bucket movement**: who moved up, who moved down, every day

## 🧰 Tools

MySQL 8 (CTEs, window functions, views, stored procedure) · Google Sheets · Google Apps Script (JDBC, time-driven triggers, UrlFetchApp, MailApp) · CRM webhook / n8n · Looker Studio (optional)

---

Author: [Anil Kumar](https://www.linkedin.com/in/anil-prajapat-data)
