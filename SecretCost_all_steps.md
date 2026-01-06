# SecretCost 全STEP統合ドキュメント

## 概要
Square POS（Terminal / iPad）のCSVデータを活用し、
MarketMan級の原価・利益分析と、xtraCHEF級の取込自動化を備えたSaaS構想。

## コンセプト
レシピは企業秘密。しかし、原価と利益は見えるべき。

多くの飲食店にとって、レシピの配合・分量は「最も守りたい知的財産」です。
一方で、原価管理・利益分析・店舗運営の数値判断には正確なデータが必要です。

SecretCostは、この矛盾をシステム設計そのもの で解決します。

## STEP一覧

### STEP 1: 目的定義・思想
- 1店舗自分用 → 複数店舗 → SaaS化を段階的に計画
- クラウド前提で設計（後からクラウド化は10倍コスト）
- MarketMan級の原価・利益分析
- xtraCHEF級のデータ取込み自動化

### STEP 2: MVP定義
- Square CSV手動アップロード
- レシピ原価計算
- 日次／月次粗利分析
- クラウド（1テナント想定だが構造はSaaS）

### STEP 3: 集計ビュー設計
売上・原価・粗利を日次・商品別に集計。

**VIEW設計の核心**
- `v_recipe_summary`: 商品×原価の基本VIEW
- `v_sales_summary`: 売上×原価×粗利の統合VIEW
- 秘密レシピは`recipe_ingredients`をJOINしない構造

### STEP 4: Square CSV取込設計
Square POS CSVの正規化と取込フロー。

**設計思想**
- CSVは`raw_files`に保存（xtraCHEF思想）
- 正規化後`parsed_sales` → `sales`
- 二重取込み防止（checksum + UNIQUE INDEX）
- Terminal / iPad 両対応

### STEP 5: 原価再計算ロジック
仕入価格変動時の再計算戦略。

**重要原則**
- 原価は上書き禁止（`effective_from`で履歴管理）
- 過去売上の粗利は絶対に変わらない
- 再計算は明示的操作のみ（自動再計算しない）

### STEP 6: 秘密のレシピ機能（差別化）
分量非表示・原価のみ共有するUI設計。

**核心機能**
- レシピ構成・配合量・使用単位を非公開
- 原価・粗利・原価率は公開
- DBレベルで`recipe_ingredients`と接続しない構造
- API設計で物理的に情報を返さない

### STEP 7: 課金設計
Free / Pro / Multi-Store プラン。

**プラン構成**
- **Free**: 1店舗、商品数30まで、CSV月1回、秘密レシピなし
- **Basic**: ¥3,000-5,000/月、1店舗、秘密レシピ3件まで
- **Pro**: ¥10,000-15,000/月、店舗数5まで、秘密レシピ無制限

### STEP 8: ローンチ準備
セキュリティ・バックアップ確認。

**チェックポイント**
- 認証・権限（JWT + Guard）
- データ整合性（二重import防止、履歴管理）
- パフォーマンス（VIEW最適化、インデックス）
- セキュリティ（秘密情報の漏洩防止）

### STEP 9: βテスト
1店舗→複数店舗展開テスト。

**βテストの目的**
- 数字は信じてもらえるか
- 秘密レシピは「価値」と認識されるか
- CSV運用が現実的か

### STEP 10: 在庫管理設計（変動使用量対応）
変動する使用量をどう扱うか。

**基本方針**
- SecretCostは「在庫管理システム」ではなく「原価・利益分析システム」
- 理論在庫ベースで原価計算（レシピ標準値 × 販売数）
- 実地棚卸で実在庫を記録（週次/月次）
- 差異を「ロス」として記録・分析

**変動使用量の扱い**
- レシピは標準値で定義（例：コーヒー豆18g）
- 理論在庫 = 初期在庫 - (標準値 × 販売数)
- 実在庫との差異は「ロス分析」として別途管理
- 原価計算は理論値ベース（変動に左右されない）

## データベース設計（ER図）

```
tenants
└─ stores
   ├─ items
   │  └─ recipes
   │      ├─ recipe_ingredients   ← 通常レシピのみ
   │      └─ recipe_cost_snapshots ← 全レシピ共通
   ├─ ingredients
   │  └─ ingredient_costs
   ├─ sales
   ├─ purchases              ← 仕入記録（在庫管理）
   ├─ physical_inventory      ← 実地棚卸（在庫管理）
   └─ inventory_variance      ← 差異記録（在庫管理）
```

**秘密レシピの構造**
- 通常レシピ: `recipe` → `recipe_ingredients` → `ingredients`
- 秘密レシピ: `recipe` → `recipe_cost_snapshots`（合計原価のみ）

## API設計

### 主要エンドポイント
- `POST /auth/login`: 認証（JWT発行、マルチテナント対応）
- `POST /square/import`: CSV取込み（owner/managerのみ）
- `GET /recipes/summary`: レシピサマリー（全ロール、秘密レシピ対応）
- `GET /recipes/{id}`: レシピ詳細（ownerのみ、配合・g/ml含む）
- `POST /recipes/{id}/recalculate`: 原価再計算（owner/managerのみ）
- `GET /sales`: 売上取得（集計VIEW活用）
- `GET /inventory`: 在庫一覧（理論在庫）
- `POST /inventory/physical`: 実地棚卸記録（owner/managerのみ）
- `GET /inventory/variance`: 差異分析

### 権限制御
- `summary` API: 全ロール閲覧可（原価・粗利のみ、`ingredients`は返さない）
- `detail` API: ownerのみ（配合・g/ml含む、秘密レシピは403）

### マルチテナント対応
- JWT payloadに`tenant_id` / `store_id` / `role`を含む
- すべてのAPIに`TenantGuard`を適用
- すべてのクエリにテナントIDを含める
- **詳細**: `multitenant_design.md` を参照

### 実装詳細
- **API設計**: `API_design_complete.md`（NestJS実装例含む）
- **マルチテナント設計**: `multitenant_design.md`（SaaS前提の完全設計）
- **データベーススキーマ**: `database_schema.sql`（実装直結版）

## 技術スタック（想定）

- **Frontend**: React / Next.js
- **Backend**: NestJS / Node.js
- **DB**: PostgreSQL
- **Auth**: JWT / RBAC
- **Infra**: Cloud（SaaS前提）

## 差別化ポイント

1. **秘密のレシピ機能**: DB構造レベルで配合を隠す
2. **Square特化**: Terminal / iPad両対応
3. **原価履歴管理**: 過去売上の粗利を守る
4. **日本市場向け**: 円単位、税込/税抜対応

## 将来像

- 多店舗・本部管理
- AIによる原価異常検知
- 原材料相場連動
- API公開
