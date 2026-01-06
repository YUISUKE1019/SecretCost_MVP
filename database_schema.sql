-- ============================================================================
-- SecretCost Database Schema (PostgreSQL)
-- 秘密レシピ対応・SaaS前提・実装直結版
-- ============================================================================
-- 
-- このスキーマは以下の設計思想に基づいています：
-- 1. マルチテナント（SaaS前提）
-- 2. 秘密レシピ機能（DB構造レベルで配合を隠す）
-- 3. 原価履歴管理（過去売上の粗利を守る）
-- 4. Square CSV前提（Terminal / iPad両対応）
-- 5. 在庫管理（理論在庫ベース）
--
-- 実行方法：
--   psql -U postgres -d secretcost -f database_schema.sql
-- ============================================================================

-- ============================================================================
-- 1. 拡張機能
-- ============================================================================

-- UUID生成用
CREATE EXTENSION IF NOT EXISTS "uuid-ossp";

-- ============================================================================
-- 2. テナント・ユーザー・店舗構造（SaaS前提）
-- ============================================================================

-- テナント（会社・事業者）
CREATE TABLE tenants (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  name TEXT NOT NULL,
  plan TEXT NOT NULL DEFAULT 'free' CHECK (plan IN ('free', 'basic', 'pro', 'enterprise')),
  created_at TIMESTAMP DEFAULT now() NOT NULL,
  updated_at TIMESTAMP DEFAULT now() NOT NULL
);

COMMENT ON TABLE tenants IS 'テナント（SaaS前提のマルチテナント構造）';
COMMENT ON COLUMN tenants.plan IS '課金プラン: free, basic, pro, enterprise';

-- ユーザー
CREATE TABLE users (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  tenant_id UUID NOT NULL REFERENCES tenants(id) ON DELETE CASCADE,
  email TEXT UNIQUE NOT NULL,
  password_hash TEXT NOT NULL,
  role TEXT NOT NULL CHECK (role IN ('owner', 'manager', 'staff')),
  created_at TIMESTAMP DEFAULT now() NOT NULL,
  updated_at TIMESTAMP DEFAULT now() NOT NULL
);

CREATE INDEX idx_users_tenant_id ON users(tenant_id);
CREATE INDEX idx_users_email ON users(email);

COMMENT ON TABLE users IS 'ユーザー（テナントに紐づく）';
COMMENT ON COLUMN users.role IS '権限: owner=全権限, manager=原価閲覧OK/配合NG, staff=売上・在庫のみ';

-- 店舗
CREATE TABLE stores (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  tenant_id UUID NOT NULL REFERENCES tenants(id) ON DELETE CASCADE,
  name TEXT NOT NULL,
  square_location_id TEXT,  -- Square API連携用
  timezone TEXT DEFAULT 'Asia/Tokyo',
  created_at TIMESTAMP DEFAULT now() NOT NULL,
  updated_at TIMESTAMP DEFAULT now() NOT NULL
);

CREATE INDEX idx_stores_tenant_id ON stores(tenant_id);

COMMENT ON TABLE stores IS '店舗（1テナントに複数店舗）';
COMMENT ON COLUMN stores.square_location_id IS 'Square API連携時のLocation ID';

-- ============================================================================
-- 3. 商品・レシピ構造（秘密レシピ対応）
-- ============================================================================

-- 商品（Squareの売上単位）
CREATE TABLE items (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  store_id UUID NOT NULL REFERENCES stores(id) ON DELETE CASCADE,
  square_item_id TEXT,  -- Square Item ID（将来API連携用）
  name TEXT NOT NULL,
  category TEXT,
  price INTEGER NOT NULL CHECK (price >= 0),  -- 円単位
  active BOOLEAN DEFAULT true,
  created_at TIMESTAMP DEFAULT now() NOT NULL,
  updated_at TIMESTAMP DEFAULT now() NOT NULL,
  UNIQUE(store_id, square_item_id)  -- 店舗内でSquare Item IDは一意
);

CREATE INDEX idx_items_store_id ON items(store_id);
CREATE INDEX idx_items_square_item_id ON items(square_item_id) WHERE square_item_id IS NOT NULL;

COMMENT ON TABLE items IS '商品（Squareの売上単位）';
COMMENT ON COLUMN items.square_item_id IS 'Square Item ID（将来API連携用）';

-- レシピ（秘密レシピ対応）
CREATE TABLE recipes (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  store_id UUID NOT NULL REFERENCES stores(id) ON DELETE CASCADE,
  item_id UUID NOT NULL REFERENCES items(id) ON DELETE CASCADE,
  is_secret BOOLEAN NOT NULL DEFAULT false,
  secret_level SMALLINT DEFAULT 0,  -- 将来拡張用（0=非秘密, 1以上=秘密レベル）
  created_by UUID REFERENCES users(id),
  created_at TIMESTAMP DEFAULT now() NOT NULL,
  updated_at TIMESTAMP DEFAULT now() NOT NULL,
  UNIQUE(store_id, item_id)  -- 1商品 = 1レシピ
);

CREATE INDEX idx_recipes_store_id ON recipes(store_id);
CREATE INDEX idx_recipes_item_id ON recipes(item_id);
CREATE INDEX idx_recipes_is_secret ON recipes(is_secret);

COMMENT ON TABLE recipes IS 'レシピ（秘密レシピ対応）';
COMMENT ON COLUMN recipes.is_secret IS 'true=秘密レシピ（recipe_ingredientsと接続しない）';
COMMENT ON COLUMN recipes.secret_level IS '将来拡張用（0=非秘密, 1以上=秘密レベル）';

-- 原材料
CREATE TABLE ingredients (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  store_id UUID NOT NULL REFERENCES stores(id) ON DELETE CASCADE,
  name TEXT NOT NULL,
  unit TEXT NOT NULL CHECK (unit IN ('g', 'ml', 'pcs', 'kg', 'L')),
  created_at TIMESTAMP DEFAULT now() NOT NULL,
  updated_at TIMESTAMP DEFAULT now() NOT NULL,
  UNIQUE(store_id, name)  -- 店舗内で原材料名は一意
);

CREATE INDEX idx_ingredients_store_id ON ingredients(store_id);

COMMENT ON TABLE ingredients IS '原材料（店舗単位）';
COMMENT ON COLUMN ingredients.unit IS '単位: g, ml, pcs, kg, L';

-- レシピ原材料（通常レシピのみ。秘密レシピはここに入れない）
CREATE TABLE recipe_ingredients (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  recipe_id UUID NOT NULL REFERENCES recipes(id) ON DELETE CASCADE,
  ingredient_id UUID NOT NULL REFERENCES ingredients(id) ON DELETE CASCADE,
  amount NUMERIC(10,2) NOT NULL CHECK (amount > 0),
  created_at TIMESTAMP DEFAULT now() NOT NULL,
  UNIQUE(recipe_id, ingredient_id)  -- 1レシピ内で同じ原材料は1回のみ
);

CREATE INDEX idx_recipe_ingredients_recipe_id ON recipe_ingredients(recipe_id);
CREATE INDEX idx_recipe_ingredients_ingredient_id ON recipe_ingredients(ingredient_id);

COMMENT ON TABLE recipe_ingredients IS 'レシピ原材料（通常レシピのみ。秘密レシピはここに入れない）';
COMMENT ON COLUMN recipe_ingredients.amount IS '使用量（g/ml/pcs単位）';

-- レシピ原価スナップショット（全レシピ共通。秘密レシピはここだけ）
CREATE TABLE recipe_cost_snapshots (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  recipe_id UUID NOT NULL REFERENCES recipes(id) ON DELETE CASCADE,
  total_cost INTEGER NOT NULL CHECK (total_cost >= 0),  -- 円単位
  calculated_at TIMESTAMP DEFAULT now() NOT NULL,
  calculated_by UUID REFERENCES users(id),
  created_at TIMESTAMP DEFAULT now() NOT NULL,
  UNIQUE(recipe_id, calculated_at)  -- 同じレシピで同じ時刻のsnapshotは1つ
);

CREATE INDEX idx_recipe_cost_snapshots_recipe_id ON recipe_cost_snapshots(recipe_id);
CREATE INDEX idx_recipe_cost_snapshots_calculated_at ON recipe_cost_snapshots(calculated_at DESC);

COMMENT ON TABLE recipe_cost_snapshots IS 'レシピ原価スナップショット（全レシピ共通。秘密レシピはここだけ）';
COMMENT ON COLUMN recipe_cost_snapshots.total_cost IS '合計原価（円単位）';
COMMENT ON COLUMN recipe_cost_snapshots.calculated_at IS '計算日時（過去売上の原価を守るため）';

-- 制約：秘密レシピはrecipe_ingredientsと接続しない
-- （アプリケーション層で強制。DBレベルでは制約不可）

-- ============================================================================
-- 4. 原材料原価（履歴管理）
-- ============================================================================

-- 原材料原価（上書き禁止・履歴管理）
CREATE TABLE ingredient_costs (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  ingredient_id UUID NOT NULL REFERENCES ingredients(id) ON DELETE CASCADE,
  cost_per_unit NUMERIC(10,2) NOT NULL CHECK (cost_per_unit > 0),
  effective_from DATE NOT NULL,  -- この日から有効
  created_at TIMESTAMP DEFAULT now() NOT NULL,
  UNIQUE(ingredient_id, effective_from)  -- 同じ原材料で同じ日付は1つ
);

CREATE INDEX idx_ingredient_costs_ingredient_id ON ingredient_costs(ingredient_id);
CREATE INDEX idx_ingredient_costs_effective_from ON ingredient_costs(effective_from DESC);

COMMENT ON TABLE ingredient_costs IS '原材料原価（上書き禁止・履歴管理）';
COMMENT ON COLUMN ingredient_costs.effective_from IS 'この日から有効（過去売上の原価を守るため）';

-- ============================================================================
-- 5. 売上データ（Square CSV前提）
-- ============================================================================

-- Square CSV生データ保存（xtraCHEF思想）
CREATE TABLE raw_files (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  tenant_id UUID NOT NULL REFERENCES tenants(id) ON DELETE CASCADE,
  source_type TEXT DEFAULT 'square_csv' CHECK (source_type IN ('square_csv', 'square_api')),
  original_filename TEXT NOT NULL,
  file_path TEXT NOT NULL,
  checksum TEXT NOT NULL,  -- SHA256、再取込み検知用
  uploaded_at TIMESTAMP DEFAULT now() NOT NULL,
  uploaded_by UUID REFERENCES users(id)
);

CREATE INDEX idx_raw_files_tenant_id ON raw_files(tenant_id);
CREATE INDEX idx_raw_files_checksum ON raw_files(checksum);

COMMENT ON TABLE raw_files IS 'Square CSV生データ保存（xtraCHEF思想：再取込み可能）';
COMMENT ON COLUMN raw_files.checksum IS 'SHA256（同じCSVの二重取込み防止）';

-- 解析済み売上（一次解析）
CREATE TABLE parsed_sales (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  raw_file_id UUID NOT NULL REFERENCES raw_files(id) ON DELETE CASCADE,
  row_number INTEGER NOT NULL,
  square_itemization_id TEXT,  -- Square Itemization ID
  square_item_id TEXT,
  item_name TEXT,
  qty INTEGER,
  net_sales INTEGER,  -- 税抜売上（円）
  discount INTEGER,
  tax INTEGER,
  sold_at TIMESTAMP,
  valid BOOLEAN DEFAULT true,
  error_message TEXT,
  created_at TIMESTAMP DEFAULT now() NOT NULL
);

CREATE INDEX idx_parsed_sales_raw_file_id ON parsed_sales(raw_file_id);
CREATE INDEX idx_parsed_sales_square_itemization_id ON parsed_sales(square_itemization_id);

COMMENT ON TABLE parsed_sales IS '解析済み売上（一次解析。失敗行も保存）';
COMMENT ON COLUMN parsed_sales.valid IS 'true=有効, false=エラー行';

-- 売上（正規化後・分析用）
CREATE TABLE sales (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  store_id UUID NOT NULL REFERENCES stores(id) ON DELETE CASCADE,
  item_id UUID NOT NULL REFERENCES items(id) ON DELETE CASCADE,
  sold_at DATE NOT NULL,
  quantity INTEGER NOT NULL CHECK (quantity != 0),  -- 返金はマイナス
  total_amount INTEGER NOT NULL,  -- 税抜売上（円）
  source TEXT DEFAULT 'square' CHECK (source IN ('square', 'square_api', 'manual')),
  raw_file_id UUID REFERENCES raw_files(id),
  created_at TIMESTAMP DEFAULT now() NOT NULL
);

CREATE INDEX idx_sales_store_id ON sales(store_id);
CREATE INDEX idx_sales_item_id ON sales(item_id);
CREATE INDEX idx_sales_sold_at ON sales(sold_at);
CREATE INDEX idx_sales_store_date ON sales(store_id, sold_at);

-- 二重計上防止（Square CSV）
CREATE UNIQUE INDEX uniq_sales_square 
ON sales(store_id, item_id, sold_at, total_amount) 
WHERE source = 'square';

COMMENT ON TABLE sales IS '売上（正規化後・分析用）';
COMMENT ON COLUMN sales.quantity IS '数量（返金はマイナス）';
COMMENT ON COLUMN sales.total_amount IS '税抜売上（円）';

-- ============================================================================
-- 6. 在庫管理（理論在庫ベース）
-- ============================================================================

-- 仕入記録
CREATE TABLE purchases (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  ingredient_id UUID NOT NULL REFERENCES ingredients(id) ON DELETE CASCADE,
  store_id UUID NOT NULL REFERENCES stores(id) ON DELETE CASCADE,
  quantity NUMERIC(10,2) NOT NULL CHECK (quantity > 0),
  unit TEXT NOT NULL CHECK (unit IN ('g', 'ml', 'pcs', 'kg', 'L')),
  cost_per_unit NUMERIC(10,2) NOT NULL CHECK (cost_per_unit > 0),
  purchased_at DATE NOT NULL,
  supplier_name TEXT,
  created_at TIMESTAMP DEFAULT now() NOT NULL
);

CREATE INDEX idx_purchases_ingredient_id ON purchases(ingredient_id);
CREATE INDEX idx_purchases_store_id ON purchases(store_id);
CREATE INDEX idx_purchases_purchased_at ON purchases(purchased_at);

COMMENT ON TABLE purchases IS '仕入記録（在庫管理の初期在庫計算用）';

-- 実地棚卸
CREATE TABLE physical_inventory (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  ingredient_id UUID NOT NULL REFERENCES ingredients(id) ON DELETE CASCADE,
  store_id UUID NOT NULL REFERENCES stores(id) ON DELETE CASCADE,
  counted_quantity NUMERIC(10,2) NOT NULL CHECK (counted_quantity >= 0),
  counted_at TIMESTAMP NOT NULL,
  counted_by UUID REFERENCES users(id),
  notes TEXT,
  created_at TIMESTAMP DEFAULT now() NOT NULL
);

CREATE INDEX idx_physical_inventory_ingredient_id ON physical_inventory(ingredient_id);
CREATE INDEX idx_physical_inventory_store_id ON physical_inventory(store_id);
CREATE INDEX idx_physical_inventory_counted_at ON physical_inventory(counted_at DESC);

COMMENT ON TABLE physical_inventory IS '実地棚卸（実在庫記録）';

-- 在庫差異記録
CREATE TABLE inventory_variance (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  ingredient_id UUID NOT NULL REFERENCES ingredients(id) ON DELETE CASCADE,
  store_id UUID NOT NULL REFERENCES stores(id) ON DELETE CASCADE,
  theoretical_stock NUMERIC(10,2),
  physical_stock NUMERIC(10,2),
  variance NUMERIC(10,2),  -- 差異（理論 - 実在庫）
  variance_percentage NUMERIC(5,2),  -- 差異率（%）
  counted_at TIMESTAMP NOT NULL,
  notes TEXT,
  created_at TIMESTAMP DEFAULT now() NOT NULL
);

CREATE INDEX idx_inventory_variance_ingredient_id ON inventory_variance(ingredient_id);
CREATE INDEX idx_inventory_variance_store_id ON inventory_variance(store_id);
CREATE INDEX idx_inventory_variance_counted_at ON inventory_variance(counted_at DESC);

COMMENT ON TABLE inventory_variance IS '在庫差異記録（理論在庫 vs 実在庫）';
COMMENT ON COLUMN inventory_variance.variance IS '差異（理論 - 実在庫。マイナス=ロス）';

-- ============================================================================
-- 7. VIEW定義（集計・分析用）
-- ============================================================================

-- レシピサマリーVIEW（商品×原価。秘密レシピ対応）
CREATE OR REPLACE VIEW v_recipe_summary AS
SELECT
  r.id AS recipe_id,
  r.store_id,
  i.id AS item_id,
  i.name AS item_name,
  i.price AS item_price,
  r.is_secret,
  rcs.total_cost,
  (i.price - rcs.total_cost) AS gross_profit,
  ROUND(
    (i.price - rcs.total_cost)::numeric / NULLIF(i.price, 0),
    4
  ) AS gross_margin
FROM recipes r
JOIN items i ON r.item_id = i.id
JOIN recipe_cost_snapshots rcs ON rcs.recipe_id = r.id
WHERE rcs.calculated_at = (
  SELECT MAX(calculated_at) 
  FROM recipe_cost_snapshots 
  WHERE recipe_id = r.id
);

COMMENT ON VIEW v_recipe_summary IS 'レシピサマリー（商品×原価。秘密レシピ対応。ingredientsはJOINしない）';

-- 売上サマリーVIEW（売上×原価×粗利）
CREATE OR REPLACE VIEW v_sales_summary AS
SELECT
  s.store_id,
  s.sold_at,
  i.id AS item_id,
  i.name AS item_name,
  SUM(s.quantity) AS total_qty,
  SUM(s.total_amount) AS total_sales,
  SUM(rcs.total_cost * ABS(s.quantity)) AS total_cost,  -- ABSで返金対応
  SUM(s.total_amount) - SUM(rcs.total_cost * ABS(s.quantity)) AS gross_profit,
  ROUND(
    (SUM(s.total_amount) - SUM(rcs.total_cost * ABS(s.quantity)))::numeric / 
    NULLIF(SUM(s.total_amount), 0),
    4
  ) AS gross_margin
FROM sales s
JOIN items i ON s.item_id = i.id
JOIN recipes r ON r.item_id = i.id
JOIN recipe_cost_snapshots rcs ON rcs.recipe_id = r.id
WHERE rcs.calculated_at = (
  SELECT MAX(calculated_at) 
  FROM recipe_cost_snapshots 
  WHERE recipe_id = r.id
  AND calculated_at <= s.sold_at
)
GROUP BY
  s.store_id,
  s.sold_at,
  i.id,
  i.name;

COMMENT ON VIEW v_sales_summary IS '売上サマリー（売上×原価×粗利。MarketMan級分析）';

-- 理論在庫VIEW（レシピ連動・アイテム単位減算）
CREATE OR REPLACE VIEW v_theoretical_inventory AS
SELECT
  i.id AS ingredient_id,
  i.name AS ingredient_name,
  i.store_id,
  i.unit,
  -- 初期在庫（仕入データ）
  COALESCE(SUM(p.quantity), 0) AS initial_stock,
  -- 理論消費量（レシピ × 売上）
  COALESCE(SUM(ri.amount * ABS(s.quantity)), 0) AS theoretical_consumption,
  -- 理論在庫
  COALESCE(SUM(p.quantity), 0) - COALESCE(SUM(ri.amount * ABS(s.quantity)), 0) AS theoretical_stock,
  -- 最終消費日時
  MAX(s.sold_at) AS last_consumption_at
FROM ingredients i
LEFT JOIN purchases p ON i.id = p.ingredient_id
LEFT JOIN recipe_ingredients ri ON i.id = ri.ingredient_id
LEFT JOIN recipes r ON ri.recipe_id = r.id AND r.is_secret = false  -- 秘密レシピは除外
LEFT JOIN sales s ON r.item_id = s.item_id
GROUP BY i.id, i.name, i.store_id, i.unit;

COMMENT ON VIEW v_theoretical_inventory IS '理論在庫VIEW（レシピ連動・アイテム単位減算。秘密レシピは除外）';

-- ============================================================================
-- 8. 制約・チェック（データ整合性）
-- ============================================================================

-- 秘密レシピはrecipe_cost_snapshotsが必須
-- （アプリケーション層で強制。DBレベルでは制約不可）

-- 通常レシピはrecipe_ingredientsが必須
-- （アプリケーション層で強制。DBレベルでは制約不可）

-- ============================================================================
-- 9. 更新日時自動更新（Trigger）
-- ============================================================================

-- updated_at自動更新関数
CREATE OR REPLACE FUNCTION update_updated_at_column()
RETURNS TRIGGER AS $$
BEGIN
  NEW.updated_at = now();
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

-- 各テーブルにTrigger設定
CREATE TRIGGER update_tenants_updated_at BEFORE UPDATE ON tenants
  FOR EACH ROW EXECUTE FUNCTION update_updated_at_column();

CREATE TRIGGER update_users_updated_at BEFORE UPDATE ON users
  FOR EACH ROW EXECUTE FUNCTION update_updated_at_column();

CREATE TRIGGER update_stores_updated_at BEFORE UPDATE ON stores
  FOR EACH ROW EXECUTE FUNCTION update_updated_at_column();

CREATE TRIGGER update_items_updated_at BEFORE UPDATE ON items
  FOR EACH ROW EXECUTE FUNCTION update_updated_at_column();

CREATE TRIGGER update_recipes_updated_at BEFORE UPDATE ON recipes
  FOR EACH ROW EXECUTE FUNCTION update_updated_at_column();

CREATE TRIGGER update_ingredients_updated_at BEFORE UPDATE ON ingredients
  FOR EACH ROW EXECUTE FUNCTION update_updated_at_column();

-- ============================================================================
-- 10. 初期データ（開発用）
-- ============================================================================

-- 開発用テナント（必要に応じてコメントアウト）
-- INSERT INTO tenants (id, name, plan) 
-- VALUES ('00000000-0000-0000-0000-000000000001', '開発用テナント', 'pro');

-- ============================================================================
-- スキーマ作成完了
-- ============================================================================

-- 確認用クエリ例：
-- SELECT table_name FROM information_schema.tables 
-- WHERE table_schema = 'public' ORDER BY table_name;

