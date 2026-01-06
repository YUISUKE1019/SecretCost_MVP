# STEP4 Square CSV取込設計

## 目的
Square POS CSVの正規化と取込フロー。
xtraCHEF級の「自動取込み」思想を実現する。

## Square CSVの前提

### CSVの種類
Square（Terminal / iPad）から出力されるCSVは主に：
- **売上CSV（Sales）**: 日付、商品名、商品ID、数量、合計金額
- **原価情報は一切ない**

### Terminal / iPad 両対応
- CSVフォーマットは同一
- `Item ID` / `Itemization ID`は共通体系
- 取込みロジックは1本でOK

---

## 設計思想（xtraCHEF思想）

### ❌ やってはいけない
- CSVを直接`sales`テーブルに入れる
- 取込み後に元ファイルを捨てる

### ✅ 正しい設計
```
Square CSV
 ↓（保存）
raw_files
 ↓（解析）
parsed_sales
 ↓（検証）
sales（正規化）
```

---

## データベース設計

### raw_files（生データ保存）
```sql
CREATE TABLE raw_files (
  id UUID PRIMARY KEY,
  tenant_id UUID REFERENCES tenants(id),
  source_type TEXT DEFAULT 'square_csv',
  original_filename TEXT NOT NULL,
  file_path TEXT NOT NULL,
  checksum TEXT NOT NULL,  -- SHA256、再取込み検知用
  uploaded_at TIMESTAMP DEFAULT now()
);
```

**ポイント**
- checksum（SHA256）必須
- 同じCSVの二重取込み防止

---

### parsed_sales（一次解析）
```sql
CREATE TABLE parsed_sales (
  id UUID PRIMARY KEY,
  raw_file_id UUID REFERENCES raw_files(id),
  row_number INTEGER,
  square_item_id TEXT,
  item_name TEXT,
  qty INTEGER,
  net_sales INTEGER,
  discount INTEGER,
  tax INTEGER,
  sold_at TIMESTAMP,
  valid BOOLEAN,
  error_message TEXT
);
```

**目的**
- CSV構造の揺れを吸収
- デバッグ可能にする
- 失敗行も保存（xtraCHEF的）

---

### sales（正規化後・分析用）
```sql
CREATE TABLE sales (
  id UUID PRIMARY KEY,
  store_id UUID REFERENCES stores(id),
  item_id UUID REFERENCES items(id),
  sold_at DATE NOT NULL,
  quantity INTEGER NOT NULL,
  total_amount INTEGER NOT NULL,
  source TEXT DEFAULT 'square'
);
```

**条件**
- `valid = true`
- `item_id`がマッピング済み

---

## Square CSVで使う列（確定）

| 意味 | Square CSV 列名（例） |
|------|---------------------|
| 取引ID | Transaction ID |
| 明細ID | Itemization ID |
| 日時 | Date |
| 商品ID | Item ID |
| 商品名 | Item |
| 数量 | Quantity |
| 税抜売上 | Net Sales |
| 割引 | Discounts |
| 税 | Tax |
| 返金 | Refund |

**優先順位**: `Net Sales`が最優先

---

## 正規化キー（超重要）

```
raw_file_id + Itemization ID
```

**理由**
- Terminal / iPad 混在でも重複ゼロ
- 同じCSVを何回入れてもOK

---

## NestJS実装設計

### APIエンドポイント
```
POST /import/square/sales
Authorization: Bearer JWT
Content-Type: multipart/form-data
```

**権限**: owner / manager のみ許可（staffは不可）

---

### Controller（概念）
```typescript
@Post('square/sales')
@Roles('owner', 'manager')
@UseInterceptors(FileInterceptor('file'))
uploadSales(@UploadedFile() file, @Req() req) {
  return this.importService.importSquareSales(file, req.user);
}
```

---

### ImportServiceの責務分離
```typescript
importSquareSales(file, user) {
  const rows = parseCsv(file);

  for (row of rows) {
    upsertItem(row);
    upsertSale(row);
  }
}
```

**ポイント**: 1行 = 1売上明細（Squareの仕様に忠実）

---

## 商品マスタ同期（items）

### UPSERTロジック
```sql
INSERT INTO items (id, store_id, square_item_id, name, price)
VALUES (...)
ON CONFLICT (square_item_id)
DO UPDATE SET
  name = EXCLUDED.name,
  price = EXCLUDED.price;
```

**思想**: Squareがマスタの正

---

## 売上データUPSERT（sales）

### 二重計上防止
```sql
CREATE UNIQUE INDEX uniq_sales_square
ON sales(store_id, item_id, sold_at, total_amount);
```

**効果**: 同じCSVを何回入れてもOK

---

## 税込・税抜の扱い（MVP）

### 割り切る方針
- Square CSVの「合計金額」をそのまま`total_amount`
- 税区分は後回し
- 原価・粗利比較には十分

---

## よくある地雷

### ❌ やってはいけない
- CSVの列順に依存
- 商品名だけでJOIN
- import時に原価計算

### ✅ 必ずやる
- ヘッダ名でマッピング
- `square_item_id`最優先
- 原価は`snapshot`任せ

---

## 再取込み設計（xtraCHEF思想）

### なぜ必要か
- 原価ロジック修正
- CSVパーサー修正
- 過去データ再分析

### 実装方針
- `raw_files`は削除しない
- `parsed_sales` / `sales`は再生成可能
- `raw_file_id`で削除・再投入

---

## 将来拡張（伏線）

この設計だと以下が簡単：
- Square API直接連携
- UberEats / 出前館 CSV追加
- 複数POS統合

**方法**: import層を差し替えるだけ
