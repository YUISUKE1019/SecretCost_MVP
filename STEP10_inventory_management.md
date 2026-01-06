# STEP10 在庫管理設計（変動使用量対応）

## 問題設定

### 実務的な課題
**例：アイスオーツラテ**
- コーヒー豆の使用量が杯毎に変動する（味の調整により18g ± 2g程度）
- レシピは固定値（例：18g）で定義されている
- 実際の在庫消費は変動する

**質問**: このような場合、在庫管理における豆の在庫量はどのように管理するか？

---

## SecretCostの在庫管理方針

### 基本思想
SecretCostは**「在庫管理システム」ではなく「原価・利益分析システム」**です。

在庫管理は**原価分析の補助機能**として位置づけます。

---

## 在庫トラッキングの実装レベル

### MarketManレベルの要件
1. **高精度な在庫トラッキング**
2. **自動消費反映**（POS連動でリアルタイムに在庫が減る）
3. **レシピ連動**（アイテム単位でリアルタイム減算）
4. **実在庫と理論在庫の差異分析**

### SecretCostの現在の実装状況

| 要件 | 実装状況 | 詳細 |
|------|---------|------|
| 高精度トラッキング | ✅ 実装済み | VIEWで理論在庫を計算 |
| レシピ連動 | ✅ 実装済み | レシピ × 売上で自動計算 |
| アイテム単位減算 | ✅ 実装済み | 商品別に在庫消費を計算 |
| **リアルタイム自動反映** | ⚠️ **部分実装** | CSV取込み後に自動計算 |
| 差異分析 | ✅ 実装済み | 理論在庫 vs 実在庫 |

---

## 現在の実装：バッチ処理ベース（MVP）

### 在庫消費の流れ
```
Square POS（売上発生）
      │
      ▼
Square CSV出力（手動 or 自動）
      │
      ▼
SecretCost CSV取込み（手動アップロード）
      │
      ▼
sales テーブルに保存
      │
      ▼
v_theoretical_inventory VIEW で自動計算
      │
      ▼
理論在庫が自動更新
```

**特徴**
- ✅ レシピ連動：実装済み
- ✅ アイテム単位：実装済み
- ⚠️ リアルタイム性：CSV取込みが必要（数時間〜1日遅れ）

---

## MarketManレベルへの到達方法

### 方法1: Square API連携（推奨・将来拡張）

#### 設計
```
Square POS（売上発生）
      │
      ▼
Square Webhook / API（リアルタイム）
      │
      ▼
SecretCost API（自動受信）
      │
      ▼
sales テーブルに即時保存
      │
      ▼
v_theoretical_inventory VIEW で即時計算
      │
      ▼
理論在庫がリアルタイム更新
```

#### 実装要件
```typescript
// Square Webhook受信
@Post('/webhook/square')
async handleSquareWebhook(@Body() payload) {
  // 売上データを即座に処理
  await this.salesService.createFromSquare(payload);
  
  // 在庫を即座に更新
  await this.inventoryService.updateTheoreticalStock();
}
```

**効果**
- ✅ リアルタイム自動消費反映
- ✅ MarketManレベル到達
- ⚠️ Square API連携が必要（有料プランの可能性）

---

### 方法2: 定期同期（中間段階）

#### 設計
```
Square POS（売上発生）
      │
      ▼
SecretCost 定期同期ジョブ（5分〜1時間ごと）
      │
      ▼
Square API で最新売上を取得
      │
      ▼
sales テーブルに保存
      │
      ▼
理論在庫を自動更新
```

**効果**
- ✅ 準リアルタイム（5分〜1時間遅れ）
- ✅ MarketManに近いレベル
- ✅ 実装が比較的簡単

---

## 現在の実装詳細

### 理論在庫計算VIEW（実装済み）

```sql
CREATE VIEW v_theoretical_inventory AS
SELECT
  i.id AS ingredient_id,
  i.name AS ingredient_name,
  i.store_id,
  -- 初期在庫（仕入データ）
  COALESCE(SUM(p.quantity), 0) AS initial_stock,
  -- 理論消費量（レシピ × 売上）
  COALESCE(SUM(ri.amount * s.quantity), 0) AS theoretical_consumption,
  -- 理論在庫
  COALESCE(SUM(p.quantity), 0) - COALESCE(SUM(ri.amount * s.quantity), 0) AS theoretical_stock,
  -- 最終更新日時（最新の売上日時）
  MAX(s.sold_at) AS last_consumption_at
FROM ingredients i
LEFT JOIN purchases p ON i.id = p.ingredient_id
LEFT JOIN recipe_ingredients ri ON i.id = ri.ingredient_id
LEFT JOIN recipes r ON ri.recipe_id = r.id
LEFT JOIN sales s ON r.item_id = s.item_id
GROUP BY i.id, i.name, i.store_id;
```

**特徴**
- ✅ レシピ連動：`recipe_ingredients`と`sales`をJOIN
- ✅ アイテム単位：商品別に在庫消費を計算
- ✅ 自動計算：VIEWなので常に最新

---

### 在庫消費の自動反映ロジック

```sql
-- 売上が追加されると、VIEWが自動で在庫を更新
-- 例：アイスオーツラテ 1杯販売

-- 1. sales テーブルに追加
INSERT INTO sales (item_id, quantity, sold_at)
VALUES ('ice-oat-latte-id', 1, '2026-01-05 10:30:00');

-- 2. VIEWが自動で在庫を計算
SELECT * FROM v_theoretical_inventory
WHERE ingredient_id = 'coffee-bean-id';

-- 結果：
-- theoretical_consumption: +18g（自動計算）
-- theoretical_stock: -18g（自動更新）
```

**ポイント**
- ✅ レシピ連動：実装済み
- ✅ 自動反映：VIEWなので自動
- ⚠️ リアルタイム性：CSV取込みが必要

---

## リアルタイム化の実装（将来拡張）

### Square API連携設計

#### 1. Square Webhook設定
```typescript
// Square Webhook受信エンドポイント
@Post('/webhook/square')
@UseGuards(SquareWebhookGuard)
async handleSquareWebhook(
  @Body() payload: SquareWebhookPayload,
  @Req() req: Request
) {
  // 売上データを即座に処理
  const sales = await this.squareService.parseWebhook(payload);
  
  // sales テーブルに保存
  await this.salesService.bulkCreate(sales);
  
  // 在庫を即座に更新（VIEWは自動更新されるが、キャッシュクリア）
  await this.inventoryService.invalidateCache();
  
  return { success: true };
}
```

#### 2. 在庫更新の即時反映
```typescript
// 在庫サービス
async updateTheoreticalStock(storeId: string) {
  // VIEWを再計算（実際は自動だが、明示的に実行）
  const inventory = await this.db.query(`
    SELECT * FROM v_theoretical_inventory
    WHERE store_id = $1
  `, [storeId]);
  
  // キャッシュを更新
  await this.cache.set(`inventory:${storeId}`, inventory);
  
  // WebSocketでリアルタイム通知（オプション）
  this.websocket.emit('inventory:updated', inventory);
}
```

---

## MarketManレベルとの比較

| 機能 | MarketMan | SecretCost（現在） | SecretCost（API連携後） |
|------|-----------|-------------------|----------------------|
| レシピ連動 | ✅ | ✅ | ✅ |
| アイテム単位減算 | ✅ | ✅ | ✅ |
| 自動消費反映 | ✅ リアルタイム | ⚠️ バッチ（CSV後） | ✅ リアルタイム |
| 理論在庫計算 | ✅ | ✅ | ✅ |
| 差異分析 | ✅ | ✅ | ✅ |
| POS連携 | ✅ API | ⚠️ CSV | ✅ API |

---

## MVPでの推奨アプローチ

### 現時点（MVP）
- ✅ **理論在庫ベース**で実装済み
- ✅ **レシピ連動・アイテム単位減算**は実装済み
- ⚠️ **リアルタイム性**はCSV取込み後（数時間〜1日遅れ）

**理由**
1. CSV取込みで十分（原価分析には遅延は問題ない）
2. Square API連携は有料プランの可能性
3. MVPでは「正確性」が「リアルタイム性」より重要

---

## 将来拡張ロードマップ

### Phase 1: MVP（現在）
- CSV取込みベース
- 理論在庫自動計算
- レシピ連動・アイテム単位減算

### Phase 2: 準リアルタイム（β後）
- Square API定期同期（5分〜1時間ごと）
- 準リアルタイム在庫更新

### Phase 3: 完全リアルタイム（Proプラン）
- Square Webhook連携
- リアルタイム自動消費反映
- MarketManレベル到達

---

## まとめ

### Q: MarketManレベルの高精度・自動消費反映・レシピ連動（アイテム単位でリアルタイム減算）の設計になっていますか？

### A: 部分実装

**実装済み ✅**
- レシピ連動：実装済み（レシピ × 売上で自動計算）
- アイテム単位減算：実装済み（VIEWで商品別に計算）
- 高精度トラッキング：実装済み（理論在庫を正確に計算）

**未実装 ⚠️**
- リアルタイム自動反映：CSV取込み後に自動計算（数時間〜1日遅れ）

**到達方法**
- Square API連携でリアルタイム化可能
- MVPではCSV取込みで十分（原価分析には遅延は問題ない）
- ProプランでSquare API連携を実装予定

**結論**
- レシピ連動・アイテム単位減算は**MarketManレベル**
- リアルタイム性は**Square API連携で到達可能**
- MVPでは**正確性を優先**（リアルタイム性は後回し）
