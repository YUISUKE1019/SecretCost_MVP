# STEP5 原価再計算ロジック

## 目的
仕入価格変動時の再計算戦略。
MarketMan / xtraCHEF両方の弱点を潰す設計。

## なぜ原価再計算は事故るのか

### よくある失敗
1. `ingredient_cost`を更新
2. 全レシピを再計算
3. **過去売上の粗利が変わる** 😱

**問題**: 経営分析として致命的

---

## SecretCostの基本思想

### 原価は「計算結果」を保存する
- 計算式は保存しない
- つまり：

| 項目 | 扱い |
|------|------|
| `ingredient_cost` | 履歴管理 |
| `recipe_cost` | snapshot |
| `sales` | snapshot × 数量 |

---

## ingredient_costsの正しい持ち方

```sql
CREATE TABLE ingredient_costs (
  id UUID PRIMARY KEY,
  ingredient_id UUID REFERENCES ingredients(id),
  cost_per_unit NUMERIC(10,2) NOT NULL,
  effective_from DATE NOT NULL
);
```

**ポイント**
- 上書き禁止
- 常にINSERT
- 価格改定は「履歴追加」

---

## レシピ原価の再計算ルール

### 再計算が走るタイミング（3つだけ）
1. レシピ内容を変更したとき
2. 新しい`ingredient_cost`が追加されたとき
3. 手動で「再計算」ボタンを押したとき

---

## 再計算処理の中身（通常レシピ）

```sql
SELECT
  SUM(
    ri.amount * ic.cost_per_unit
  ) AS total_cost
FROM recipe_ingredients ri
JOIN ingredient_costs ic
  ON ic.ingredient_id = ri.ingredient_id
WHERE ri.recipe_id = :recipe_id
  AND ic.effective_from <= CURRENT_DATE
ORDER BY ic.effective_from DESC
LIMIT 1;
```

**ポイント**: 最新原価のみ使用

---

## 秘密レシピの再計算（重要）

### ルール
- `ingredient`を触らない
- オーナーが直接原価入力

```sql
INSERT INTO recipe_cost_snapshots
(recipe_id, total_cost)
VALUES (:recipe_id, :manual_cost);
```

**ポイント**: 計算ロジックすら存在しない

---

## snapshotの正しい使い分け

| タイミング | snapshot |
|-----------|----------|
| 仕入れ価格変更 | 新規作成 |
| レシピ変更 | 新規作成 |
| 過去修正 | ❌ |

**原則**: `sales`は常にその時点の`snapshot`を参照

---

## 「もし価格が違ったら？」分析（拡張）

### What-if分析用テーブル（将来）
```sql
CREATE TABLE hypothetical_costs (
  recipe_id UUID REFERENCES recipes(id),
  assumed_cost NUMERIC(10,2),
  label TEXT
);
```

**ポイント**: 本番データは汚さない

---

## API設計（再計算）

```
POST /recipes/:id/recalculate
```

**権限**: owner / manager のみ

**処理**
- secretは`manual_cost`必須
- 通常レシピは自動計算

---

## 他社との決定的差

| 項目 | MarketMan | xtraCHEF | SecretCost |
|------|-----------|----------|------------|
| 過去粗利固定 | △ | △ | ◎ |
| 秘密レシピ | × | △ | ◎ |
| What-if分析 | × | △ | ◎ |
| 原価ロジック透明 | × | × | ◎ |

---

## 実務での運用イメージ

1. 仕入れ価格が上がる
2. `ingredient_costs`に追加
3. 「再計算」押す
4. **今日以降の粗利だけ変わる**
5. **過去は不変**

**効果**: 経営者が一番欲しい挙動

---

## エラー・異常検知

### 必須エラー
| 状態 | 対応 |
|------|------|
| 秘密レシピ × snapshotなし | ❌ 計算停止 |
| 原価0円 | ❌ 警告 |
| 売価 < 原価 | 🚨 赤アラート |
| 原価率 > 80% | ⚠️ 黄アラート |

---

## 監査・説明責任を担保する設計

### なぜこの原価なのか
- **通常レシピ**: 原材料 × 単価 × 数量
- **秘密レシピ**: 「○年○月○日確定原価」

**snapshotがあることで**
- 過去数字の再現
- 税理士・共同経営者への説明
- 不正疑念の排除
