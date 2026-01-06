# SecretCost API設計完全版（実装直結）

## 概要

NestJS前提のAPI設計。秘密レシピ対応・マルチテナント・Square CSV取込みを含む完全版。

**技術スタック**
- Framework: NestJS
- Auth: JWT + Passport
- DB: PostgreSQL (TypeORM / Prisma)
- Validation: class-validator

---

## 1. 認証・権限API

> **マルチテナント設計との連携**
> 認証・権限・テナント分離の詳細は `multitenant_design.md` を参照してください。
> この章では、APIエンドポイントとリクエスト/レスポンス形式に焦点を当てます。

### 1.1 ログイン

#### エンドポイント
```
POST /auth/login
Content-Type: application/json
```

#### リクエスト
```json
{
  "email": "owner@example.com",
  "password": "password123"
}
```

#### レスポンス（成功）
```json
{
  "access_token": "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9...",
  "user": {
    "id": "user-uuid",
    "email": "owner@example.com",
    "role": "owner",
    "tenant_id": "tenant-uuid",
    "store_id": "store-uuid"
  }
}
```

#### JWT Payload構造
```typescript
{
  sub: "user-uuid",           // user.id
  email: "owner@example.com",
  role: "owner",               // owner | manager | staff
  tenant_id: "tenant-uuid",    // マルチテナント分離用（必須）
  store_id: "store-uuid",      // 店舗分離用（将来拡張）
  iat: 1234567890,
  exp: 1234567890
}
```

**詳細**: `multitenant_design.md` 2章「認証・認可（JWT + RBAC）」を参照

#### NestJS実装例
```typescript
// auth.controller.ts
@Controller('auth')
export class AuthController {
  constructor(private authService: AuthService) {}

  @Post('login')
  async login(@Body() loginDto: LoginDto) {
    return this.authService.login(loginDto);
  }
}

// auth.service.ts
async login(loginDto: LoginDto) {
  const user = await this.validateUser(loginDto.email, loginDto.password);
  if (!user) {
    throw new UnauthorizedException('Invalid credentials');
  }

  const payload = {
    sub: user.id,
    email: user.email,
    role: user.role,
    tenant_id: user.tenant_id,
    store_id: user.store_id,  // デフォルト店舗
  };

  return {
    access_token: this.jwtService.sign(payload),
    user: {
      id: user.id,
      email: user.email,
      role: user.role,
      tenant_id: user.tenant_id,
      store_id: user.store_id,
    },
  };
}
```

**詳細**: `multitenant_design.md` 3章「テナント分離の実装」を参照

---

## 2. Square CSV取込みAPI

### 2.1 CSV取込み

#### エンドポイント
```
POST /square/import
Authorization: Bearer {token}
Content-Type: multipart/form-data
```

#### リクエスト
```
file: [CSVファイル]
store_id: "store-uuid"  // オプション（JWTから取得可）
```

#### レスポンス（成功）
```json
{
  "success": true,
  "raw_file_id": "raw-file-uuid",
  "total_rows": 320,
  "success_count": 318,
  "error_count": 2,
  "errors": [
    {
      "row": 15,
      "message": "Item ID not found"
    }
  ]
}
```

#### NestJS実装例
```typescript
// square.controller.ts
@Controller('square')
@UseGuards(JwtAuthGuard, TenantGuard, RolesGuard)
@Roles('owner', 'manager')
export class SquareController {
  constructor(private squareService: SquareService) {}

  @Post('import')
  @UseInterceptors(FileInterceptor('file'))
  async importCsv(
    @UploadedFile() file: Express.Multer.File,
    @TenantId() tenantId: string,
    @Req() req: Request,
  ) {
    const user = req.user;
    return this.squareService.importCsv(file, tenantId, user.storeId, user.id);
  }
}

// square.service.ts
async importCsv(
  file: Express.Multer.File,
  tenantId: string,
  storeId: string,
  userId: string,
) {
  // 1. ファイル保存（raw_files）
  const checksum = this.calculateChecksum(file.buffer);
  const rawFile = await this.saveRawFile(file, tenantId, checksum, userId);

  // 2. CSV解析
  const parsedRows = await this.parseCsv(file.buffer);

  // 3. 商品マスタ同期・売上登録
  let successCount = 0;
  let errorCount = 0;
  const errors = [];

  for (const row of parsedRows) {
    try {
      // 商品マスタUPSERT
      const item = await this.upsertItem(storeId, row.square_item_id, row.item_name, row.price);

      // 売上登録
      await this.createSale(storeId, item.id, row);

      // parsed_salesに保存
      await this.saveParsedSale(rawFile.id, row, true);

      successCount++;
    } catch (error) {
      await this.saveParsedSale(rawFile.id, row, false, error.message);
      errors.push({ row: row.row_number, message: error.message });
      errorCount++;
    }
  }

  return {
    success: true,
    raw_file_id: rawFile.id,
    total_rows: parsedRows.length,
    success_count: successCount,
    error_count: errorCount,
    errors,
  };
}
```

---

## 3. レシピAPI（秘密レシピ対応）

### 3.1 レシピサマリー（全ロール）

#### エンドポイント
```
GET /recipes/summary?store_id={store_id}&item_id={item_id}
Authorization: Bearer {token}
```

#### クエリパラメータ
- `store_id`: 店舗ID（必須）
- `item_id`: 商品ID（オプション、指定時は1商品のみ）

#### レスポンス（全ロール共通）
```json
{
  "recipes": [
    {
      "recipe_id": "recipe-uuid",
      "item_id": "item-uuid",
      "item_name": "カフェラテ",
      "item_price": 800,
      "is_secret": false,
      "total_cost": 120,
      "gross_profit": 680,
      "gross_margin": 0.85
    },
    {
      "recipe_id": "secret-recipe-uuid",
      "item_id": "item-uuid-2",
      "item_name": "シグネチャーラテ",
      "item_price": 600,
      "is_secret": true,
      "total_cost": 180,
      "gross_profit": 420,
      "gross_margin": 0.70
    }
  ]
}
```

**重要**: `ingredients` / `recipe_ingredients`は一切返さない

#### NestJS実装例
```typescript
// recipes.controller.ts
@Controller('recipes')
@UseGuards(JwtAuthGuard, TenantGuard)
export class RecipesController {
  constructor(private recipesService: RecipesService) {}

  @Get('summary')
  async getSummary(
    @Query('store_id') storeId: string,
    @Query('item_id') itemId?: string,
    @TenantId() tenantId: string,
  ) {
    return this.recipesService.getSummary(tenantId, storeId, itemId);
  }
}

// recipes.service.ts
async getSummary(tenantId: string, storeId: string, itemId?: string) {
  // VIEWを直接使用（ingredientsはJOINしない）
  const query = this.repository
    .createQueryBuilder('rs')
    .select([
      'rs.recipe_id',
      'rs.item_id',
      'rs.item_name',
      'rs.item_price',
      'rs.is_secret',
      'rs.total_cost',
      'rs.gross_profit',
      'rs.gross_margin',
    ])
    .from('v_recipe_summary', 'rs')
    .where('rs.store_id = :storeId', { storeId });

  if (itemId) {
    query.andWhere('rs.item_id = :itemId', { itemId });
  }

  const recipes = await query.getRawMany();

  return { recipes };
}
```

---

### 3.2 レシピ詳細（ownerのみ）

#### エンドポイント
```
GET /recipes/{recipe_id}
Authorization: Bearer {token}
```

#### レスポンス（ownerのみ）
```json
{
  "recipe_id": "recipe-uuid",
  "item_id": "item-uuid",
  "item_name": "カフェラテ",
  "is_secret": false,
  "ingredients": [
    {
      "ingredient_id": "ingredient-uuid",
      "name": "コーヒー豆",
      "amount": 18.0,
      "unit": "g"
    },
    {
      "ingredient_id": "ingredient-uuid-2",
      "name": "ミルク",
      "amount": 180.0,
      "unit": "ml"
    }
  ],
  "total_cost": 120,
  "calculated_at": "2026-01-05T10:00:00Z"
}
```

**重要**: `is_secret = true`の場合、`ingredients`は空配列または403

#### NestJS実装例
```typescript
// recipes.controller.ts
@Get(':id')
@UseGuards(JwtAuthGuard, TenantGuard, RolesGuard)
@Roles('owner')
async getDetail(
  @Param('id') recipeId: string,
  @TenantId() tenantId: string,
) {
  return this.recipesService.getDetail(tenantId, recipeId);
}

// recipes.service.ts
async getDetail(tenantId: string, recipeId: string) {
  const recipe = await this.repository.findOne({
    where: { id: recipeId },
    relations: ['item'],
  });

  if (!recipe) {
    throw new NotFoundException('Recipe not found');
  }

  // 秘密レシピはingredientsを返さない
  let ingredients = [];
  if (!recipe.is_secret) {
    ingredients = await this.recipeIngredientsRepository.find({
      where: { recipe_id: recipeId },
      relations: ['ingredient'],
    });
  }

  const snapshot = await this.snapshotRepository.findOne({
    where: { recipe_id: recipeId },
    order: { calculated_at: 'DESC' },
  });

  return {
    recipe_id: recipe.id,
    item_id: recipe.item_id,
    item_name: recipe.item.name,
    is_secret: recipe.is_secret,
    ingredients: ingredients.map(ri => ({
      ingredient_id: ri.ingredient_id,
      name: ri.ingredient.name,
      amount: ri.amount,
      unit: ri.ingredient.unit,
    })),
    total_cost: snapshot?.total_cost || 0,
    calculated_at: snapshot?.calculated_at || null,
  };
}
```

---

### 3.3 原価再計算

#### エンドポイント
```
POST /recipes/{recipe_id}/recalculate
Authorization: Bearer {token}
Content-Type: application/json
```

#### リクエスト
```json
{
  "manual_cost": 230  // 秘密レシピの場合のみ必須
}
```

#### レスポンス
```json
{
  "success": true,
  "recipe_id": "recipe-uuid",
  "total_cost": 182,
  "calculated_at": "2026-01-05T10:00:00Z"
}
```

#### NestJS実装例
```typescript
// recipes.controller.ts
@Post(':id/recalculate')
@UseGuards(JwtAuthGuard, TenantGuard, RolesGuard)
@Roles('owner', 'manager')
async recalculate(
  @Param('id') recipeId: string,
  @Body() dto: RecalculateDto,
  @TenantId() tenantId: string,
  @Req() req: Request,
) {
  return this.recipesService.recalculate(tenantId, recipeId, dto, req.user.id);
}

// recipes.service.ts
async recalculate(
  tenantId: string,
  recipeId: string,
  dto: RecalculateDto,
  userId: string,
) {
  const recipe = await this.repository.findOne({
    where: { id: recipeId },
  });

  if (!recipe) {
    throw new NotFoundException('Recipe not found');
  }

  let totalCost: number;

  if (recipe.is_secret) {
    // 秘密レシピ：手動原価入力
    if (!dto.manual_cost) {
      throw new BadRequestException('manual_cost is required for secret recipes');
    }
    totalCost = dto.manual_cost;
  } else {
    // 通常レシピ：自動計算
    totalCost = await this.calculateRecipeCost(recipeId);
  }

  // snapshot作成（過去売上の原価を守る）
  const snapshot = await this.snapshotRepository.save({
    recipe_id: recipeId,
    total_cost: totalCost,
    calculated_by: userId,
    calculated_at: new Date(),
  });

  return {
    success: true,
    recipe_id: recipeId,
    total_cost: totalCost,
    calculated_at: snapshot.calculated_at,
  };
}

private async calculateRecipeCost(recipeId: string): Promise<number> {
  const ingredients = await this.recipeIngredientsRepository.find({
    where: { recipe_id: recipeId },
    relations: ['ingredient'],
  });

  let totalCost = 0;

  for (const ri of ingredients) {
    const latestCost = await this.ingredientCostsRepository.findOne({
      where: { ingredient_id: ri.ingredient_id },
      order: { effective_from: 'DESC' },
    });

    if (!latestCost) {
      throw new BadRequestException(`Cost not found for ingredient: ${ri.ingredient.name}`);
    }

    totalCost += ri.amount * latestCost.cost_per_unit;
  }

  return Math.round(totalCost);
}
```

---

## 4. 売上・原価・粗利API（集計VIEW活用）

### 4.1 売上一覧

#### エンドポイント
```
GET /sales?store_id={store_id}&date_from={date}&date_to={date}
Authorization: Bearer {token}
```

#### レスポンス
```json
{
  "sales": [
    {
      "sold_at": "2026-01-05",
      "item_id": "item-uuid",
      "item_name": "カフェラテ",
      "total_qty": 320,
      "total_sales": 256000,
      "total_cost": 38400,
      "gross_profit": 217600,
      "gross_margin": 0.85
    }
  ],
  "summary": {
    "total_sales": 1280000,
    "total_cost": 384000,
    "total_profit": 896000,
    "avg_margin": 0.70
  }
}
```

#### NestJS実装例
```typescript
// sales.controller.ts
@Controller('sales')
@UseGuards(JwtAuthGuard, TenantGuard)
export class SalesController {
  constructor(private salesService: SalesService) {}

  @Get()
  async getSales(
    @Query('store_id') storeId: string,
    @Query('date_from') dateFrom?: string,
    @Query('date_to') dateTo?: string,
    @TenantId() tenantId: string,
  ) {
    return this.salesService.getSales(tenantId, storeId, dateFrom, dateTo);
  }
}

// sales.service.ts
async getSales(
  tenantId: string,
  storeId: string,
  dateFrom?: string,
  dateTo?: string,
) {
  const query = this.repository
    .createQueryBuilder('ss')
    .select([
      'ss.sold_at',
      'ss.item_id',
      'ss.item_name',
      'ss.total_qty',
      'ss.total_sales',
      'ss.total_cost',
      'ss.gross_profit',
      'ss.gross_margin',
    ])
    .from('v_sales_summary', 'ss')
    .where('ss.store_id = :storeId', { storeId });

  if (dateFrom) {
    query.andWhere('ss.sold_at >= :dateFrom', { dateFrom });
  }
  if (dateTo) {
    query.andWhere('ss.sold_at <= :dateTo', { dateTo });
  }

  const sales = await query.getRawMany();

  // サマリー計算
  const summary = sales.reduce(
    (acc, s) => ({
      total_sales: acc.total_sales + s.total_sales,
      total_cost: acc.total_cost + s.total_cost,
      total_profit: acc.total_profit + s.gross_profit,
    }),
    { total_sales: 0, total_cost: 0, total_profit: 0 },
  );

  summary.avg_margin =
    summary.total_sales > 0
      ? summary.total_profit / summary.total_sales
      : 0;

  return { sales, summary };
}
```

---

## 5. 在庫管理API（理論在庫）

### 5.1 理論在庫一覧

#### エンドポイント
```
GET /inventory?store_id={store_id}
Authorization: Bearer {token}
```

#### レスポンス
```json
{
  "inventory": [
    {
      "ingredient_id": "ingredient-uuid",
      "ingredient_name": "コーヒー豆",
      "unit": "g",
      "initial_stock": 5000.0,
      "theoretical_consumption": 1800.0,
      "theoretical_stock": 3200.0,
      "last_consumption_at": "2026-01-05T10:30:00Z"
    }
  ]
}
```

#### NestJS実装例
```typescript
// inventory.controller.ts
@Controller('inventory')
@UseGuards(JwtAuthGuard, TenantGuard)
export class InventoryController {
  constructor(private inventoryService: InventoryService) {}

  @Get()
  async getInventory(
    @Query('store_id') storeId: string,
    @TenantId() tenantId: string,
  ) {
    return this.inventoryService.getTheoreticalInventory(tenantId, storeId);
  }
}

// inventory.service.ts
async getTheoreticalInventory(tenantId: string, storeId: string) {
  const inventory = await this.repository
    .createQueryBuilder('ti')
    .select([
      'ti.ingredient_id',
      'ti.ingredient_name',
      'ti.unit',
      'ti.initial_stock',
      'ti.theoretical_consumption',
      'ti.theoretical_stock',
      'ti.last_consumption_at',
    ])
    .from('v_theoretical_inventory', 'ti')
    .where('ti.store_id = :storeId', { storeId })
    .getRawMany();

  return { inventory };
}
```

---

### 5.2 実地棚卸記録

#### エンドポイント
```
POST /inventory/physical
Authorization: Bearer {token}
Content-Type: application/json
```

#### リクエスト
```json
{
  "store_id": "store-uuid",
  "inventory": [
    {
      "ingredient_id": "ingredient-uuid",
      "counted_quantity": 3050.0,
      "notes": "週次棚卸"
    }
  ]
}
```

#### レスポンス
```json
{
  "success": true,
  "variances": [
    {
      "ingredient_id": "ingredient-uuid",
      "ingredient_name": "コーヒー豆",
      "theoretical_stock": 3200.0,
      "physical_stock": 3050.0,
      "variance": 150.0,
      "variance_percentage": 4.7
    }
  ]
}
```

---

## 6. マルチテナント対応

> **詳細は `multitenant_design.md` を参照**
> 
> - テナント分離の実装パターン → `multitenant_design.md` 3章
> - 権限制御の実装 → `multitenant_design.md` 4章
> - 課金プランとの連携 → `multitenant_design.md` 6章
> - セキュリティ考慮事項 → `multitenant_design.md` 7章

### 6.1 API実装での注意点

#### すべてのエンドポイントにTenantGuardを適用
```typescript
@Controller('recipes')
@UseGuards(JwtAuthGuard, TenantGuard)  // 必須
export class RecipesController {
  // ...
}
```

#### すべてのクエリにテナントIDを含める
```typescript
async findAll(@TenantId() tenantId: string) {
  return this.repository
    .createQueryBuilder('item')
    .innerJoin('item.store', 'store')
    .where('store.tenant_id = :tenantId', { tenantId })
    .getMany();
}
```

**詳細**: `multitenant_design.md` 3章「テナント分離の実装」を参照

---

## 7. エラーハンドリング

### 7.1 エラーレスポンス形式

```json
{
  "statusCode": 403,
  "message": "Secret recipe access denied",
  "error": "Forbidden"
}
```

### 7.2 カスタム例外

```typescript
// exceptions/secret-recipe.exception.ts
export class SecretRecipeAccessException extends ForbiddenException {
  constructor() {
    super('Secret recipe access denied. Owner role required.');
  }
}

// 使用例
if (recipe.is_secret && userRole !== 'owner') {
  throw new SecretRecipeAccessException();
}
```

---

## 8. API設計のまとめ

### エンドポイント一覧

| メソッド | エンドポイント | 権限 | 説明 |
|---------|---------------|------|------|
| POST | `/auth/login` | 公開 | ログイン |
| POST | `/square/import` | owner, manager | CSV取込み |
| GET | `/recipes/summary` | 全ロール | レシピサマリー |
| GET | `/recipes/{id}` | owner | レシピ詳細 |
| POST | `/recipes/{id}/recalculate` | owner, manager | 原価再計算 |
| GET | `/sales` | 全ロール | 売上一覧 |
| GET | `/inventory` | 全ロール | 理論在庫 |
| POST | `/inventory/physical` | owner, manager | 実地棚卸 |

### 重要な設計原則

1. **秘密レシピはAPIで物理的に返さない**
   - `summary` API: `ingredients`は含まない
   - `detail` API: ownerのみ、秘密レシピは403

2. **マルチテナント分離**
   - すべてのクエリに`tenant_id`を含める
   - GuardでテナントIDを自動付与
   - **詳細**: `multitenant_design.md` を参照

3. **VIEWを活用**
   - `v_recipe_summary`: レシピサマリー
   - `v_sales_summary`: 売上サマリー
   - `v_theoretical_inventory`: 理論在庫

4. **原価履歴を守る**
   - `recipe_cost_snapshots`で過去売上の原価を保護
   - 再計算は新しいsnapshotを作成

---

## 9. 関連ドキュメント

### マルチテナント設計
詳細は `multitenant_design.md` を参照：
- 認証・認可（JWT + RBAC）
- テナント分離の実装パターン
- 権限制御の実装
- 課金プランとの連携
- セキュリティ考慮事項

### データベーススキーマ
詳細は `database_schema.sql` と `database_schema_guide.md` を参照：
- テナント・ユーザー・店舗構造
- 秘密レシピ対応のテーブル設計
- VIEW定義

---

## 10. 実装チェックリスト

- [ ] JWT payloadに`tenant_id` / `store_id` / `role`が含まれる（`multitenant_design.md` 2章）
- [ ] すべてのAPIに`TenantGuard`を適用（`multitenant_design.md` 3章）
- [ ] 秘密レシピの`summary` APIで`ingredients`を返さない
- [ ] 秘密レシピの`detail` APIでowner以外は403
- [ ] VIEWを活用して集計（JOINを避ける）
- [ ] エラーハンドリングが統一されている
- [ ] マルチテナント分離がすべてのクエリで実装されている（`multitenant_design.md` 3章）

---

このAPI設計により、NestJS実装に直接落とし込めます。
マルチテナント関連の詳細は `multitenant_design.md` を参照してください。

