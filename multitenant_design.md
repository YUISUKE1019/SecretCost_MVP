# SecretCost マルチテナント設計完全版（SaaS前提）

## 概要

SecretCostのマルチテナント設計。SaaS化を見据えた完全なテナント分離・権限制御・課金連携を含む。

**設計思想**
- 1店舗自分用 → 複数店舗 → SaaS化を段階的に計画
- 最初からマルチテナント前提で設計（後から追加は10倍コスト）
- データ分離・権限制御・課金連携を統合設計

---

## 1. マルチテナント構造（データベースレベル）

### 1.1 テナント階層

```
tenants（テナント）
└─ users（ユーザー）
└─ stores（店舗）
   ├─ items（商品）
   ├─ ingredients（原材料）
   ├─ sales（売上）
   └─ ...（すべてのデータ）
```

**重要原則**
- すべてのデータは`tenant_id`または`store_id`経由でテナントに紐づく
- テナント間のデータアクセスは物理的に不可能

### 1.2 テナント分離の実装パターン

#### パターン1: 直接テナントID（推奨）
```sql
-- テナントIDを直接持つテーブル
CREATE TABLE tenants (
  id UUID PRIMARY KEY,
  name TEXT NOT NULL,
  plan TEXT NOT NULL
);

CREATE TABLE users (
  id UUID PRIMARY KEY,
  tenant_id UUID NOT NULL REFERENCES tenants(id),  -- 直接参照
  email TEXT NOT NULL
);
```

#### パターン2: 店舗経由（SecretCost採用）
```sql
-- 店舗経由でテナントに紐づく
CREATE TABLE stores (
  id UUID PRIMARY KEY,
  tenant_id UUID NOT NULL REFERENCES tenants(id),
  name TEXT NOT NULL
);

CREATE TABLE items (
  id UUID PRIMARY KEY,
  store_id UUID NOT NULL REFERENCES stores(id),  -- 店舗経由
  name TEXT NOT NULL
);
```

**メリット**
- 1テナントに複数店舗対応が自然
- 店舗単位の権限制御が可能
- 将来の多店舗展開に強い

---

## 2. 認証・認可（JWT + RBAC）

### 2.1 JWT Payload構造

```typescript
interface JwtPayload {
  sub: string;           // user.id
  email: string;
  role: 'owner' | 'manager' | 'staff';
  tenant_id: string;     // マルチテナント分離用（必須）
  store_id: string;      // 店舗分離用（将来拡張）
  iat: number;
  exp: number;
}
```

**重要ポイント**
- `tenant_id`は必須（すべてのクエリで使用）
- `store_id`は将来の多店舗対応用（現在はデフォルト店舗）

### 2.2 ロール定義

| ロール | 権限 | 説明 |
|--------|------|------|
| **owner** | 全権限 | テナントオーナー、すべての操作可能 |
| **manager** | 制限あり | 原価閲覧OK、秘密レシピの配合はNG |
| **staff** | 閲覧のみ | 売上・在庫閲覧のみ、編集不可 |

### 2.3 権限マトリクス

| 機能 | owner | manager | staff |
|------|-------|---------|-------|
| テナント設定 | ✅ | ❌ | ❌ |
| 店舗管理 | ✅ | ❌ | ❌ |
| ユーザー管理 | ✅ | ❌ | ❌ |
| CSV取込み | ✅ | ✅ | ❌ |
| レシピ作成 | ✅ | ✅ | ❌ |
| 秘密レシピ作成 | ✅ | ❌ | ❌ |
| レシピ詳細閲覧 | ✅ | ⚠️ | ❌ |
| 原価・粗利閲覧 | ✅ | ✅ | ✅ |
| 在庫管理 | ✅ | ✅ | ✅ |
| 実地棚卸 | ✅ | ✅ | ❌ |

**注意**: `manager`のレシピ詳細閲覧は、秘密レシピでない場合のみ可

---

## 3. テナント分離の実装（NestJS）

### 3.1 TenantGuard（テナント分離）

```typescript
// tenant.guard.ts
import { Injectable, CanActivate, ExecutionContext } from '@nestjs/common';

@Injectable()
export class TenantGuard implements CanActivate {
  canActivate(context: ExecutionContext): boolean {
    const request = context.switchToHttp().getRequest();
    const user = request.user;  // JWTから取得

    if (!user || !user.tenantId) {
      throw new UnauthorizedException('Tenant ID not found');
    }

    // テナントIDをリクエストに付与
    request.tenantId = user.tenantId;
    request.storeId = user.storeId || null;

    return true;
  }
}
```

**使用例**
```typescript
@Controller('recipes')
@UseGuards(JwtAuthGuard, TenantGuard)  // すべてのエンドポイントに適用
export class RecipesController {
  // ...
}
```

### 3.2 TenantIdデコレータ

```typescript
// tenant.decorator.ts
import { createParamDecorator, ExecutionContext } from '@nestjs/common';

export const TenantId = createParamDecorator(
  (data: unknown, ctx: ExecutionContext): string => {
    const request = ctx.switchToHttp().getRequest();
    return request.tenantId;
  },
);

export const StoreId = createParamDecorator(
  (data: unknown, ctx: ExecutionContext): string | null => {
    const request = ctx.switchToHttp().getRequest();
    return request.storeId;
  },
);
```

**使用例**
```typescript
@Get()
async findAll(@TenantId() tenantId: string) {
  return this.service.findAll(tenantId);
}
```

### 3.3 クエリでのテナント分離

#### パターン1: 直接テナントID
```typescript
// users.service.ts
async findAll(tenantId: string) {
  return this.repository.find({
    where: { tenant_id: tenantId },
  });
}
```

#### パターン2: 店舗経由（SecretCost）
```typescript
// items.service.ts
async findAll(tenantId: string, storeId?: string) {
  const query = this.repository
    .createQueryBuilder('item')
    .innerJoin('item.store', 'store')
    .where('store.tenant_id = :tenantId', { tenantId });

  if (storeId) {
    query.andWhere('item.store_id = :storeId', { storeId });
  }

  return query.getMany();
}
```

---

## 4. 権限制御の実装

### 4.1 RolesGuard

```typescript
// roles.guard.ts
import { Injectable, CanActivate, ExecutionContext } from '@nestjs/common';
import { Reflector } from '@nestjs/core';

@Injectable()
export class RolesGuard implements CanActivate {
  constructor(private reflector: Reflector) {}

  canActivate(context: ExecutionContext): boolean {
    const requiredRoles = this.reflector.get<string[]>(
      'roles',
      context.getHandler(),
    );

    if (!requiredRoles) {
      return true;  // 権限指定なし = 全ロール可
    }

    const request = context.switchToHttp().getRequest();
    const user = request.user;

    return requiredRoles.includes(user.role);
  }
}
```

### 4.2 Rolesデコレータ

```typescript
// roles.decorator.ts
import { SetMetadata } from '@nestjs/common';

export const Roles = (...roles: string[]) => SetMetadata('roles', roles);
```

### 4.3 使用例

```typescript
@Controller('recipes')
@UseGuards(JwtAuthGuard, TenantGuard, RolesGuard)
export class RecipesController {
  @Get('summary')
  @Roles('owner', 'manager', 'staff')  // 全ロール可
  async getSummary(@TenantId() tenantId: string) {
    return this.service.getSummary(tenantId);
  }

  @Get(':id')
  @Roles('owner')  // ownerのみ
  async getDetail(
    @Param('id') recipeId: string,
    @TenantId() tenantId: string,
  ) {
    return this.service.getDetail(tenantId, recipeId);
  }

  @Post('import')
  @Roles('owner', 'manager')  // owner/managerのみ
  async import(@TenantId() tenantId: string) {
    return this.service.import(tenantId);
  }
}
```

---

## 5. 秘密レシピと権限制御

### 5.1 秘密レシピの権限チェック

```typescript
// recipes.service.ts
async getDetail(tenantId: string, recipeId: string, userRole: string) {
  const recipe = await this.repository.findOne({
    where: { id: recipeId },
    relations: ['item', 'item.store'],
  });

  // 1. テナントチェック
  if (recipe.item.store.tenant_id !== tenantId) {
    throw new ForbiddenException('Access denied');
  }

  // 2. 秘密レシピの権限チェック
  if (recipe.is_secret && userRole !== 'owner') {
    throw new ForbiddenException('Secret recipe access denied');
  }

  // 3. 通常レシピでもmanagerは制限あり
  if (!recipe.is_secret && userRole === 'staff') {
    throw new ForbiddenException('Staff cannot view recipe details');
  }

  // 以下、通常処理...
}
```

### 5.2 秘密レシピ作成の権限チェック

```typescript
async createSecretRecipe(
  tenantId: string,
  dto: CreateRecipeDto,
  userRole: string,
) {
  // ownerのみ秘密レシピ作成可能
  if (dto.is_secret && userRole !== 'owner') {
    throw new ForbiddenException('Only owner can create secret recipes');
  }

  // 課金プランチェック（後述）
  if (dto.is_secret) {
    await this.checkSecretRecipeLimit(tenantId);
  }

  // 以下、通常処理...
}
```

---

## 6. 課金プランとの連携

### 6.1 プラン定義

```typescript
enum Plan {
  FREE = 'free',
  BASIC = 'basic',
  PRO = 'pro',
  ENTERPRISE = 'enterprise',
}

interface PlanLimits {
  store_limit: number;
  secret_recipe_limit: number | null;  // null = 無制限
  csv_import_limit: number | null;
  user_limit: number | null;
}
```

### 6.2 プラン制限の実装

```typescript
// plans.service.ts
const PLAN_LIMITS: Record<Plan, PlanLimits> = {
  free: {
    store_limit: 1,
    secret_recipe_limit: 0,  // 秘密レシピ不可
    csv_import_limit: 1,     // 月1回
    user_limit: 1,
  },
  basic: {
    store_limit: 1,
    secret_recipe_limit: 3,
    csv_import_limit: null,  // 無制限
    user_limit: 5,
  },
  pro: {
    store_limit: 5,
    secret_recipe_limit: null,  // 無制限
    csv_import_limit: null,
    user_limit: null,
  },
  enterprise: {
    store_limit: null,  // 無制限
    secret_recipe_limit: null,
    csv_import_limit: null,
    user_limit: null,
  },
};
```

### 6.3 プランチェックGuard

```typescript
// plan.guard.ts
@Injectable()
export class PlanGuard implements CanActivate {
  constructor(
    private tenantsService: TenantsService,
    private reflector: Reflector,
  ) {}

  async canActivate(context: ExecutionContext): Promise<boolean> {
    const requiredFeature = this.reflector.get<string>(
      'feature',
      context.getHandler(),
    );

    if (!requiredFeature) {
      return true;
    }

    const request = context.switchToHttp().getRequest();
    const tenantId = request.tenantId;

    const tenant = await this.tenantsService.findOne(tenantId);
    const limits = PLAN_LIMITS[tenant.plan];

    // 機能制限チェック
    switch (requiredFeature) {
      case 'secret_recipe':
        if (limits.secret_recipe_limit === 0) {
          throw new ForbiddenException('Secret recipe not available in free plan');
        }
        // 件数チェック
        const count = await this.countSecretRecipes(tenantId);
        if (limits.secret_recipe_limit !== null && count >= limits.secret_recipe_limit) {
          throw new ForbiddenException('Secret recipe limit reached');
        }
        break;
      // 他の機能チェック...
    }

    return true;
  }
}
```

### 6.4 使用例

```typescript
@Post()
@UseGuards(JwtAuthGuard, TenantGuard, PlanGuard)
@Feature('secret_recipe')  // プランチェック
async createRecipe(@Body() dto: CreateRecipeDto) {
  return this.service.create(dto);
}
```

---

## 7. セキュリティ考慮事項

### 7.1 データ漏洩防止

#### 原則1: すべてのクエリにテナントIDを含める
```typescript
// ❌ NG: テナントIDなし
async findAll() {
  return this.repository.find();  // 全テナントのデータが取得される
}

// ✅ OK: テナントID必須
async findAll(tenantId: string) {
  return this.repository.find({
    where: { tenant_id: tenantId },
  });
}
```

#### 原則2: リクエストパラメータのテナントIDは信頼しない
```typescript
// ❌ NG: リクエストから取得
async findOne(@Param('id') id: string, @Query('tenant_id') tenantId: string) {
  return this.repository.findOne({ where: { id, tenant_id: tenantId } });
}

// ✅ OK: JWTから取得
async findOne(@Param('id') id: string, @TenantId() tenantId: string) {
  return this.repository.findOne({ where: { id, tenant_id: tenantId } });
}
```

### 7.2 権限エスカレーション防止

```typescript
// ❌ NG: リクエストからroleを取得
async updateUser(@Body() dto: UpdateUserDto) {
  const user = await this.repository.findOne({ where: { id: dto.id } });
  user.role = dto.role;  // 危険！
  return this.repository.save(user);
}

// ✅ OK: JWTからroleを取得
async updateUser(
  @Param('id') id: string,
  @Body() dto: UpdateUserDto,
  @Req() req: Request,
) {
  const currentUser = req.user;
  
  // ownerのみ他ユーザーのrole変更可能
  if (dto.role && currentUser.role !== 'owner') {
    throw new ForbiddenException('Only owner can change user role');
  }

  const user = await this.repository.findOne({ where: { id } });
  if (user.tenant_id !== currentUser.tenantId) {
    throw new ForbiddenException('Access denied');
  }

  // 以下、更新処理...
}
```

---

## 8. マルチテナント設計のまとめ

### 8.1 実装チェックリスト

- [ ] すべてのテーブルに`tenant_id`または`store_id`が含まれる
- [ ] すべてのAPIに`TenantGuard`を適用
- [ ] すべてのクエリにテナントIDを含める
- [ ] JWT payloadに`tenant_id`が含まれる
- [ ] リクエストパラメータのテナントIDを信頼しない
- [ ] 権限チェックが実装されている
- [ ] プラン制限が実装されている
- [ ] 秘密レシピの権限チェックが実装されている

### 8.2 重要な設計原則

1. **データ分離**: テナント間のデータアクセスは物理的に不可能
2. **権限制御**: ロールベースで機能を制限
3. **プラン連携**: 課金プランで機能を制限
4. **セキュリティ**: リクエストパラメータを信頼しない

---

## 9. API設計との連携

### 9.1 API設計での参照

マルチテナント関連の実装詳細は `multitenant_design.md` を参照。

API設計（`API_design_complete.md`）では以下を参照：
- 認証・権限API → マルチテナント設計 2章
- テナント分離 → マルチテナント設計 3章
- 権限制御 → マルチテナント設計 4章
- 課金連携 → マルチテナント設計 6章

### 9.2 実装の流れ

1. **マルチテナント設計**（このドキュメント）で全体像を把握
2. **API設計**で各エンドポイントの実装
3. **データベーススキーマ**でデータ構造を確認

---

この設計により、1店舗からSaaS化まで段階的に拡張可能です。

