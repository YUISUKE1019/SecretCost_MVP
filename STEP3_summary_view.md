# STEP3 集計VIEW設計

## 目的
売上・原価・粗利を日次・商品別に集計。
MarketMan級の原価・利益分析を実現する。

## 設計思想

### なぜVIEWを使うのか
- 「APIでロジックを書く」のではなく「DBに集計思想を刻む」ため
- 開発者が誤って`ingredient`をJOINすることを防ぐ
- summaryごとに計算ロジックがズレることを防ぐ
- SaaS化時に性能が破綻しない

### 秘密レシピの扱い
- `ingredients` / `recipe_ingredients`は一切登場しない
- secret / non-secretの区別は`is_secret`フラグのみ
- 原価は`recipe_cost_snapshots`から取得

## VIEW定義

### 1. v_recipe_summary（商品×原価の基本VIEW）

```sql
CREATE VIEW v_recipe_summary AS
SELECT
  r.id           AS recipe_id,
  r.store_id,
  i.id           AS item_id,
  i.name         AS item_name,
  i.price        AS item_price,
  r.is_secret,
  s.total_cost,
  (i.price - s.total_cost)            AS gross_profit,
  ROUND(
    (i.price - s.total_cost)::numeric / NULLIF(i.price, 0),
    4
  ) AS gross_margin
FROM recipes r
JOIN items i
  ON r.item_id = i.id
JOIN recipe_cost_snapshots s
  ON s.recipe_id = r.id;
```

**セキュリティ的に重要な点**
- `ingredients` / `recipe_ingredients`は一切登場しない
- secret / non-secretの区別は`is_secret`フラグのみ

---

### 2. v_sales_summary（売上×原価×粗利の統合VIEW）

```sql
CREATE VIEW v_sales_summary AS
SELECT
  s.store_id,
  s.sold_at,
  i.id AS item_id,
  i.name AS item_name,
  SUM(s.quantity) AS total_qty,
  SUM(s.total_amount) AS total_sales,
  SUM(rcs.total_cost * s.quantity) AS total_cost,
  SUM(s.total_amount) - SUM(rcs.total_cost * s.quantity) AS gross_profit
FROM sales s
JOIN items i
  ON s.item_id = i.id
JOIN recipes r
  ON r.item_id = i.id
JOIN recipe_cost_snapshots rcs
  ON rcs.recipe_id = r.id
GROUP BY
  s.store_id,
  s.sold_at,
  i.id,
  i.name;
```

**これがMarketMan並み分析の核心**

---

## APIでの使用例

### 日次summary
```sql
SELECT *
FROM v_sales_summary
WHERE store_id = :store_id
  AND sold_at BETWEEN :from AND :to
ORDER BY sold_at DESC;
```

### 商品別粗利ランキング
```sql
SELECT
  item_name,
  SUM(total_sales) AS sales,
  SUM(gross_profit) AS profit
FROM v_sales_summary
WHERE store_id = :store_id
GROUP BY item_name
ORDER BY profit DESC;
```

**ポイント**: APIに計算ロジックは不要

---

## パフォーマンス最適化

### インデックス（必須）
```sql
CREATE INDEX idx_sales_store_date
  ON sales(store_id, sold_at);

CREATE INDEX idx_recipe_snapshots_recipe
  ON recipe_cost_snapshots(recipe_id);
```

### Materialized View（将来拡張）
売上が増えたら以下を検討：

```sql
CREATE MATERIALIZED VIEW mv_sales_summary AS
SELECT * FROM v_sales_summary;

-- 夜間リフレッシュ
REFRESH MATERIALIZED VIEW mv_sales_summary;
```

**用途**
- 多店舗
- 年単位データ
- BI連携

---

## 絶対に守るルール

### ❌ やってはいけない
- summary VIEWに`ingredient` JOIN
- フロントで原価再計算
- APIで`is_secret`を条件分岐して中身を返す

### ✅ 必ずやる
- VIEWは「原価結果だけ」
- 秘密は別API
- summaryは常に同一ロジック

---

## データフロー

```
[ Square CSV ]
      │
      ▼
[ SALE テーブル ]
      │
      ▼
[ 集計クエリ ]
      │
      ▼
[ API（summary系） ]
      │
      ▼
[ UI（全ロール） ]
```

**秘密レシピ**: 配合データはこの流れに存在しない
