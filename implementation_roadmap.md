# SecretCost 実装ロードマップ（推奨順序）

## 概要

設計完了後の実装推奨順序。段階的にMVPを完成させ、1店舗運用 → SaaS化へ進む。

---

## 実装フェーズ全体像

```
Phase 1: 基盤構築（1-2週間）
  ↓
Phase 2: コア機能（2-3週間）
  ↓
Phase 3: Square CSV連携（1週間）
  ↓
Phase 4: フロントエンド（2-3週間）
  ↓
Phase 5: テスト・調整（1週間）
  ↓
MVP完成（1店舗運用開始）
```

---

## Phase 1: 基盤構築（最優先）

### 1.1 プロジェクトセットアップ
**所要時間**: 1日

- [ ] NestJSプロジェクト作成
- [ ] PostgreSQL接続設定
- [ ] 環境変数設定（.env）
- [ ] TypeORM / Prisma設定
- [ ] 基本的なディレクトリ構造

**重要**: この段階でDBスキーマを実行して動作確認

### 1.2 認証・マルチテナント基盤
**所要時間**: 3-5日

**実装順序**:
1. **JWT認証**
   - `auth.module.ts`
   - `auth.service.ts`
   - `auth.controller.ts`
   - `jwt.strategy.ts`
   - 参照: `multitenant_design.md` 2章

2. **マルチテナントGuard**
   - `tenant.guard.ts`
   - `TenantId`デコレータ
   - 参照: `multitenant_design.md` 3章

3. **権限制御**
   - `roles.guard.ts`
   - `Roles`デコレータ
   - 参照: `multitenant_design.md` 4章

4. **ログインAPI実装**
   - `POST /auth/login`
   - 参照: `API_design_complete.md` 1章

**チェックポイント**
- [ ] JWT payloadに`tenant_id` / `store_id` / `role`が含まれる
- [ ] `TenantGuard`が動作する
- [ ] `RolesGuard`が動作する

### 1.3 データベース接続・基本CRUD
**所要時間**: 2-3日

**実装順序**:
1. **Entity定義**
   - `Tenant`, `User`, `Store`エンティティ
   - TypeORM / Prisma設定

2. **Repository作成**
   - ベースRepository（テナント分離対応）
   - 参照: `multitenant_design.md` 3.3

3. **基本CRUD API**
   - `GET /stores`（テナント分離確認用）
   - `GET /users`（権限制御確認用）

**チェックポイント**
- [ ] テナント分離が動作する（他テナントのデータが見えない）
- [ ] 権限制御が動作する

---

## Phase 2: コア機能（原価・利益分析）

### 2.1 レシピ機能（通常レシピ）
**所要時間**: 3-4日

**実装順序**:
1. **Entity定義**
   - `Item`, `Recipe`, `Ingredient`, `RecipeIngredient`
   - `RecipeCostSnapshot`

2. **レシピ作成API**
   - `POST /recipes`
   - 通常レシピのみ（秘密レシピは後回し）

3. **レシピサマリーAPI**
   - `GET /recipes/summary`
   - VIEW `v_recipe_summary`を使用
   - 参照: `API_design_complete.md` 3.1

4. **原価計算ロジック**
   - `RecipeService.calculateCost()`
   - `RecipeCostSnapshot`作成
   - 参照: `STEP5_cost_recalculation.md`

**チェックポイント**
- [ ] レシピ作成できる
- [ ] 原価が正しく計算される
- [ ] `v_recipe_summary`からデータが取得できる

### 2.2 秘密レシピ機能
**所要時間**: 2-3日

**実装順序**:
1. **秘密レシピ作成API**
   - `POST /recipes`（`is_secret = true`）
   - `recipe_ingredients`を作成しない
   - 参照: `STEP6_secret_recipe_uiux.md`

2. **レシピ詳細API（ownerのみ）**
   - `GET /recipes/{id}`
   - 秘密レシピは403
   - 参照: `API_design_complete.md` 3.2

3. **権限チェック実装**
   - 秘密レシピのアクセス制御
   - 参照: `multitenant_design.md` 5章

**チェックポイント**
- [ ] 秘密レシピが作成できる
- [ ] `recipe_ingredients`が作成されない
- [ ] owner以外は403

### 2.3 売上・原価・粗利API
**所要時間**: 2-3日

**実装順序**:
1. **売上API**
   - `GET /sales`
   - VIEW `v_sales_summary`を使用
   - 参照: `API_design_complete.md` 4章

2. **ダッシュボードAPI**
   - `GET /dashboard`
   - 月次サマリー
   - 商品別粗利ランキング

**チェックポイント**
- [ ] 売上データが取得できる
- [ ] 原価・粗利が正しく計算される
- [ ] VIEWが正しく動作する

### 2.4 原価再計算API
**所要時間**: 1-2日

**実装順序**:
1. **原価再計算API**
   - `POST /recipes/{id}/recalculate`
   - 通常レシピ：自動計算
   - 秘密レシピ：手動入力
   - 参照: `API_design_complete.md` 3.3

**チェックポイント**
- [ ] 過去売上の原価が変わらない
- [ ] 新しいsnapshotが作成される

---

## Phase 3: Square CSV連携

### 3.1 CSV取込み機能
**所要時間**: 3-4日

**実装順序**:
1. **ファイルアップロード**
   - `POST /square/import`
   - `raw_files`テーブルに保存
   - 参照: `API_design_complete.md` 2章

2. **CSV解析**
   - `parsed_sales`テーブルに保存
   - エラー行も記録
   - 参照: `STEP4_square_csv_import.md`

3. **商品マスタ同期**
   - `items`テーブルUPSERT
   - Square Item ID基準

4. **売上データ登録**
   - `sales`テーブルに保存
   - 二重取込み防止

**チェックポイント**
- [ ] CSVが正しく解析される
- [ ] 商品マスタが同期される
- [ ] 売上データが登録される
- [ ] 二重取込みが防止される

---

## Phase 4: フロントエンド（Next.js）

### 4.1 認証・レイアウト
**所要時間**: 2-3日

**実装順序**:
1. **認証フロー**
   - ログイン画面
   - JWT保存・管理
   - 認証ガード（middleware）

2. **レイアウト**
   - 共通レイアウト
   - ナビゲーション
   - 参照: `SecretCost_MVP_Wireframe.md`

### 4.2 ダッシュボード
**所要時間**: 2-3日

**実装順序**:
1. **ダッシュボード画面**
   - 月次売上・粗利・原価率
   - API: `GET /dashboard`
   - 参照: `SecretCost_MVP_Wireframe.md` ②

### 4.3 レシピ管理
**所要時間**: 3-4日

**実装順序**:
1. **レシピ一覧**
   - 商品別原価・粗利
   - 秘密レシピの🔒表示
   - API: `GET /recipes/summary`

2. **レシピ詳細（summary）**
   - 全ロール共通
   - 原価・粗利表示
   - API: `GET /recipes/summary?item_id=`

3. **レシピ詳細（secret）**
   - ownerのみ
   - 配合・g/ml表示
   - API: `GET /recipes/{id}`
   - 参照: `SecretCost_MVP_Wireframe.md` ⑤⑥

### 4.4 Square CSV取込み
**所要時間**: 1-2日

**実装順序**:
1. **CSV取込み画面**
   - ファイルアップロード
   - 成功/失敗件数表示
   - API: `POST /square/import`
   - 参照: `SecretCost_MVP_Wireframe.md` ⑦

---

## Phase 5: テスト・調整

### 5.1 統合テスト
**所要時間**: 2-3日

- [ ] 認証フロー
- [ ] テナント分離
- [ ] 権限制御
- [ ] 秘密レシピ
- [ ] CSV取込み
- [ ] 原価計算

### 5.2 1店舗運用テスト
**所要時間**: 1週間

- [ ] 実際のSquare CSVを取込み
- [ ] レシピ・原価を設定
- [ ] 数字が正しいか確認
- [ ] 秘密レシピが機能するか確認

---

## 推奨実装順序（まとめ）

### ✅ 最優先（Phase 1）
1. プロジェクトセットアップ
2. 認証・マルチテナント基盤
3. データベース接続・基本CRUD

**理由**: これがないと何も動かない

### ✅ 次に優先（Phase 2）
4. レシピ機能（通常）
5. 秘密レシピ機能
6. 売上・原価・粗利API
7. 原価再計算

**理由**: SecretCostの核心機能

### ✅ その後（Phase 3）
8. Square CSV連携

**理由**: データがないと分析できない

### ✅ 最後（Phase 4）
9. フロントエンド

**理由**: バックエンドが動いてから

---

## 実装時の注意点

### 1. テナント分離を最初から実装
- 後から追加は10倍コスト
- すべてのクエリに`tenant_id`を含める

### 2. 秘密レシピは構造で守る
- `recipe_ingredients`を作成しない
- APIで`ingredients`を返さない

### 3. VIEWを活用
- JOINを避ける
- パフォーマンスを確保

### 4. 段階的にテスト
- 1機能ずつ実装・テスト
- 統合テストは最後

---

## 実装開始の準備

### 必要なもの
- [ ] PostgreSQL環境（ローカル or Cloud）
- [ ] Node.js環境（v18以上推奨）
- [ ] 設計ドキュメント（すべて完成済み）

### 推奨ツール
- **Backend**: NestJS CLI
- **DB**: pgAdmin / DBeaver
- **APIテスト**: Postman / Insomnia
- **フロント**: Next.js CLI

---

この順序で進めれば、**8-10週間でMVP完成**が可能です。

