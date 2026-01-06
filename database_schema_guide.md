# SecretCost データベーススキーマ完全ガイド

## 概要

このドキュメントは `database_schema.sql` の実装ガイドです。
秘密レシピ対応・SaaS前提のPostgreSQLスキーマの使い方を説明します。

---

## スキーマの実行方法

```bash
# PostgreSQLに接続して実行
psql -U postgres -d secretcost -f database_schema.sql

# または、データベース作成から
createdb secretcost
psql -U postgres -d secretcost -f database_schema.sql
```

---

## テーブル構成（階層構造）

```
tenants（テナント）
└─ users（ユーザー）
└─ stores（店舗）
   ├─ items（商品）
   │  └─ recipes（レシピ）
   │      ├─ recipe_ingredients（通常レシピのみ）
   │      └─ recipe_cost_snapshots（全レシピ共通）
   ├─ ingredients（原材料）
   │  └─ ingredient_costs（原価履歴）
   ├─ sales（売上）
   ├─ purchases（仕入）
   ├─ physical_inventory（実地棚卸）
   └─ inventory_variance（差異記録）
```

---

## 主要テーブル詳細

### 1. テナント・ユーザー・店舗

#### tenants（テナント）
```sql
-- テナント作成
INSERT INTO tenants (name, plan) 
VALUES ('カフェ1号店', 'basic');

-- プラン確認
SELECT id, name, plan FROM tenants;
```

**重要ポイント**
- `plan`: 課金プラン（free, basic, pro, enterprise）
- SaaS前提のマルチテナント構造

#### users（ユーザー）
```sql
-- ユーザー作成
INSERT INTO users (tenant_id, email, password_hash, role)
VALUES (
  'tenant-uuid',
  'owner@example.com',
  'hashed-password',
  'owner'
);
```

**重要ポイント**
- `role`: owner（全権限）, manager（原価閲覧OK/配合NG）, staff（売上・在庫のみ）
- `tenant_id`でテナントに紐づく

#### stores（店舗）
```sql
-- 店舗作成
INSERT INTO stores (tenant_id, name, square_location_id)
VALUES (
  'tenant-uuid',
  'カフェ1号店',
  'square-location-id'
);
```

**重要ポイント**
- `square_location_id`: Square API連携用（将来拡張）

---

### 2. 商品・レシピ（秘密レシピ対応）

#### items（商品）
```sql
-- 商品作成
INSERT INTO items (store_id, square_item_id, name, price)
VALUES (
  'store-uuid',
  'square-item-id',
  'アイスオーツラテ',
  600
);
```

**重要ポイント**
- `square_item_id`: Square Item ID（将来API連携用）
- `price`: 円単位

#### recipes（レシピ）
```sql
-- 通常レシピ作成
INSERT INTO recipes (store_id, item_id, is_secret, created_by)
VALUES (
  'store-uuid',
  'item-uuid',
  false,  -- 通常レシピ
  'user-uuid'
);

-- 秘密レシピ作成
INSERT INTO recipes (store_id, item_id, is_secret, created_by)
VALUES (
  'store-uuid',
  'item-uuid',
  true,  -- 秘密レシピ
  'user-uuid'
);
```

**重要ポイント**
- `is_secret = true`: 秘密レシピ（`recipe_ingredients`と接続しない）
- `is_secret = false`: 通常レシピ（`recipe_ingredients`が必要）

#### recipe_ingredients（通常レシピのみ）
```sql
-- 通常レシピの原材料追加
INSERT INTO recipe_ingredients (recipe_id, ingredient_id, amount)
VALUES (
  'recipe-uuid',
  'ingredient-uuid',
  18.0  -- 18g
);
```

**重要ポイント**
- 秘密レシピはここに入れない（アプリケーション層で強制）
- `amount`: 使用量（g/ml/pcs単位）

#### recipe_cost_snapshots（全レシピ共通）
```sql
-- 通常レシピ：計算後にsnapshot作成
INSERT INTO recipe_cost_snapshots (recipe_id, total_cost, calculated_by)
VALUES (
  'recipe-uuid',
  182,  -- 計算された原価
  'user-uuid'
);

-- 秘密レシピ：手動でsnapshot作成
INSERT INTO recipe_cost_snapshots (recipe_id, total_cost, calculated_by)
VALUES (
  'secret-recipe-uuid',
  230,  -- 手動入力原価
  'user-uuid'
);
```

**重要ポイント**
- 全レシピ共通（通常・秘密問わず）
- 秘密レシピはここだけ（`recipe_ingredients`なし）
- `calculated_at`: 過去売上の原価を守るため

---

### 3. 原材料・原価（履歴管理）

#### ingredients（原材料）
```sql
-- 原材料作成
INSERT INTO ingredients (store_id, name, unit)
VALUES (
  'store-uuid',
  'コーヒー豆',
  'g'
);
```

**重要ポイント**
- `unit`: g, ml, pcs, kg, L

#### ingredient_costs（原価履歴）
```sql
-- 原価追加（上書き禁止）
INSERT INTO ingredient_costs (ingredient_id, cost_per_unit, effective_from)
VALUES (
  'ingredient-uuid',
  10.0,  -- 1gあたり10円
  '2026-01-01'
);

-- 価格変更時は新しいレコードを追加
INSERT INTO ingredient_costs (ingredient_id, cost_per_unit, effective_from)
VALUES (
  'ingredient-uuid',
  11.0,  -- 1gあたり11円（値上げ）
  '2026-01-20'
);
```

**重要ポイント**
- 上書き禁止（常にINSERT）
- `effective_from`: この日から有効（過去売上の原価を守る）

---

### 4. 売上データ（Square CSV前提）

#### raw_files（生データ保存）
```sql
-- CSV取込み
INSERT INTO raw_files (tenant_id, original_filename, file_path, checksum)
VALUES (
  'tenant-uuid',
  'square_sales_20260105.csv',
  '/storage/files/xxx.csv',
  'sha256-hash'
);
```

**重要ポイント**
- `checksum`: SHA256（二重取込み防止）
- xtraCHEF思想（再取込み可能）

#### parsed_sales（一次解析）
```sql
-- CSV解析結果
INSERT INTO parsed_sales (
  raw_file_id, row_number, square_item_id, item_name, 
  qty, net_sales, sold_at, valid
)
VALUES (
  'raw-file-uuid',
  1,
  'square-item-id',
  'アイスオーツラテ',
  1,
  600,
  '2026-01-05 10:30:00',
  true
);
```

**重要ポイント**
- `valid`: true=有効, false=エラー行
- 失敗行も保存（デバッグ用）

#### sales（正規化後）
```sql
-- 売上登録
INSERT INTO sales (store_id, item_id, sold_at, quantity, total_amount, source)
VALUES (
  'store-uuid',
  'item-uuid',
  '2026-01-05',
  1,
  600,
  'square'
);
```

**重要ポイント**
- `quantity`: 返金はマイナス
- `total_amount`: 税抜売上（円）
- `source`: square, square_api, manual

---

### 5. 在庫管理（理論在庫ベース）

#### purchases（仕入記録）
```sql
-- 仕入記録
INSERT INTO purchases (ingredient_id, store_id, quantity, unit, cost_per_unit, purchased_at)
VALUES (
  'ingredient-uuid',
  'store-uuid',
  5000.0,  -- 5000g
  'g',
  0.01,  -- 1gあたり0.01円
  '2026-01-01'
);
```

**重要ポイント**
- 初期在庫計算用

#### physical_inventory（実地棚卸）
```sql
-- 実地棚卸記録
INSERT INTO physical_inventory (ingredient_id, store_id, counted_quantity, counted_at, counted_by)
VALUES (
  'ingredient-uuid',
  'store-uuid',
  3050.0,  -- 実在庫3050g
  '2026-01-05 23:00:00',
  'user-uuid'
);
```

**重要ポイント**
- 週次/月次で実在庫を記録

#### inventory_variance（差異記録）
```sql
-- 差異記録
INSERT INTO inventory_variance (
  ingredient_id, store_id, theoretical_stock, physical_stock, 
  variance, variance_percentage, counted_at
)
VALUES (
  'ingredient-uuid',
  'store-uuid',
  3200.0,  -- 理論在庫
  3050.0,  -- 実在庫
  150.0,   -- 差異（ロス）
  4.7,     -- 差異率（%）
  '2026-01-05 23:00:00'
);
```

**重要ポイント**
- `variance`: 理論 - 実在庫（マイナス=ロス）

---

## VIEWの使い方

### v_recipe_summary（レシピサマリー）
```sql
-- 商品別原価・粗利一覧
SELECT * FROM v_recipe_summary
WHERE store_id = 'store-uuid'
ORDER BY gross_profit DESC;
```

**特徴**
- 秘密レシピも含む（`is_secret`フラグで区別）
- `ingredients`はJOINしない（セキュリティ）

### v_sales_summary（売上サマリー）
```sql
-- 日次売上・原価・粗利
SELECT * FROM v_sales_summary
WHERE store_id = 'store-uuid'
  AND sold_at BETWEEN '2026-01-01' AND '2026-01-31'
ORDER BY sold_at DESC;
```

**特徴**
- MarketMan級の分析
- 過去売上の原価は`calculated_at`で参照

### v_theoretical_inventory（理論在庫）
```sql
-- 理論在庫一覧
SELECT * FROM v_theoretical_inventory
WHERE store_id = 'store-uuid'
ORDER BY theoretical_stock ASC;
```

**特徴**
- レシピ連動・アイテム単位減算
- 秘密レシピは除外（`is_secret = false`のみ）

---

## 秘密レシピの実装パターン

### 通常レシピの作成フロー
```sql
-- 1. レシピ作成
INSERT INTO recipes (store_id, item_id, is_secret) VALUES (...);

-- 2. 原材料追加
INSERT INTO recipe_ingredients (recipe_id, ingredient_id, amount) VALUES (...);

-- 3. 原価計算
-- （アプリケーション層で計算）

-- 4. snapshot作成
INSERT INTO recipe_cost_snapshots (recipe_id, total_cost) VALUES (...);
```

### 秘密レシピの作成フロー
```sql
-- 1. レシピ作成（is_secret = true）
INSERT INTO recipes (store_id, item_id, is_secret) VALUES (..., true);

-- 2. 原材料は追加しない（recipe_ingredientsに入れない）

-- 3. snapshotを直接作成（手動原価入力）
INSERT INTO recipe_cost_snapshots (recipe_id, total_cost) VALUES (..., 230);
```

**重要ポイント**
- 秘密レシピは`recipe_ingredients`と接続しない
- 原価は`recipe_cost_snapshots`のみ

---

## よくあるクエリ例

### 1. 商品別粗利ランキング
```sql
SELECT 
  item_name,
  SUM(total_sales) AS sales,
  SUM(gross_profit) AS profit,
  AVG(gross_margin) AS avg_margin
FROM v_sales_summary
WHERE store_id = 'store-uuid'
  AND sold_at >= CURRENT_DATE - INTERVAL '30 days'
GROUP BY item_name
ORDER BY profit DESC;
```

### 2. 原価率が高い商品
```sql
SELECT 
  item_name,
  total_cost,
  item_price,
  gross_margin
FROM v_recipe_summary
WHERE store_id = 'store-uuid'
  AND gross_margin < 0.5  -- 原価率50%以上
ORDER BY gross_margin ASC;
```

### 3. 在庫差異が大きい原材料
```sql
SELECT 
  i.name,
  vti.theoretical_stock,
  pi.counted_quantity AS physical_stock,
  iv.variance,
  iv.variance_percentage
FROM inventory_variance iv
JOIN ingredients i ON iv.ingredient_id = i.id
JOIN v_theoretical_inventory vti ON iv.ingredient_id = vti.ingredient_id
JOIN physical_inventory pi ON iv.ingredient_id = pi.ingredient_id
WHERE iv.store_id = 'store-uuid'
  AND ABS(iv.variance_percentage) > 5  -- 差異率5%以上
ORDER BY ABS(iv.variance_percentage) DESC;
```

---

## データ整合性チェック

### 秘密レシピの整合性チェック
```sql
-- 秘密レシピでrecipe_ingredientsが存在しないか確認
SELECT r.id, r.is_secret, COUNT(ri.id) AS ingredient_count
FROM recipes r
LEFT JOIN recipe_ingredients ri ON r.id = ri.recipe_id
WHERE r.is_secret = true
GROUP BY r.id
HAVING COUNT(ri.id) > 0;  -- 0件であるべき
```

### 全レシピにsnapshotが存在するか確認
```sql
-- snapshotがないレシピを検出
SELECT r.id, r.is_secret
FROM recipes r
LEFT JOIN recipe_cost_snapshots rcs ON r.id = rcs.recipe_id
WHERE rcs.id IS NULL;  -- 0件であるべき
```

---

## パフォーマンス最適化

### インデックス確認
```sql
-- インデックス一覧
SELECT 
  tablename,
  indexname,
  indexdef
FROM pg_indexes
WHERE schemaname = 'public'
ORDER BY tablename, indexname;
```

### クエリパフォーマンス確認
```sql
-- EXPLAIN ANALYZEで実行計画確認
EXPLAIN ANALYZE
SELECT * FROM v_sales_summary
WHERE store_id = 'store-uuid'
  AND sold_at >= CURRENT_DATE - INTERVAL '30 days';
```

---

## トラブルシューティング

### 問題1: 秘密レシピの原価が表示されない
**原因**: `recipe_cost_snapshots`が存在しない

**解決**:
```sql
-- snapshot作成
INSERT INTO recipe_cost_snapshots (recipe_id, total_cost)
VALUES ('recipe-uuid', 230);
```

### 問題2: 理論在庫が計算されない
**原因**: `recipe_ingredients`が存在しない、または秘密レシピが含まれている

**解決**:
- 通常レシピは`recipe_ingredients`を確認
- 秘密レシピは`v_theoretical_inventory`から除外される（仕様）

### 問題3: 過去売上の原価が変わる
**原因**: `recipe_cost_snapshots`の`calculated_at`が正しく参照されていない

**解決**:
- `v_sales_summary`VIEWで`calculated_at <= sold_at`を確認

---

## まとめ

このスキーマは以下の設計思想に基づいています：

1. **マルチテナント**: SaaS前提
2. **秘密レシピ**: DB構造レベルで配合を隠す
3. **原価履歴**: 過去売上の粗利を守る
4. **Square前提**: Terminal / iPad両対応
5. **在庫管理**: 理論在庫ベース

実装時は、このガイドを参照しながら進めてください。

