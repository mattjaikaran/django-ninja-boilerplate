# Architecture Documentation

This document provides a comprehensive overview of the Django Ninja Boilerplate architecture, including system design, component relationships, and deployment strategies.

## Table of Contents

- [System Overview](#system-overview)
- [Target Architecture](#target-architecture)
- [Application Architecture](#application-architecture)
- [Progressive Controller Patterns](#progressive-controller-patterns)
- [Docker Architecture](#docker-architecture)
- [Database Schema](#database-schema)
- [API Design](#api-design)
- [Authentication Flow](#authentication-flow)
- [Background Tasks](#background-tasks)
- [Real-Time Messaging](./REALTIME.md) (Centrifugo)
- [Deployment Options](#deployment-options)

---

## System Overview

### High-Level Architecture

```mermaid
graph TB
    subgraph Clients["Client Applications"]
        Web["Web"]
        Mobile["Mobile"]
        IoT["IoT"]
        ThirdParty["Third-party Services"]
    end

    LB["Load Balancer / CDN<br/>(Nginx, CloudFlare, AWS ALB)"]

    subgraph API["Django API Cluster"]
        API1["Django API Instance 1<br/>(Gunicorn)"]
        API2["Django API Instance 2<br/>(Gunicorn)"]
        APIN["Django API Instance N<br/>(Gunicorn)"]
    end

    PG[("PostgreSQL<br/>Primary DB")]
    Redis[("Valkey<br/>Cache / Broker")]
    Celery["Celery Workers"]

    Clients --> LB --> API
    API1 & API2 & APIN --> PG
    API1 & API2 & APIN --> Redis
    API1 & API2 & APIN --> Celery
```

### Component Summary

| Component | Purpose | Technology |
|-----------|---------|------------|
| **API Server** | REST API endpoints | Django Ninja + Gunicorn |
| **Database** | Persistent data storage | PostgreSQL 17 |
| **Cache/Broker** | Caching & message queue | Valkey 8 (Redis-compatible) |
| **Task Queue** | Background job processing | Celery |
| **Scheduler** | Periodic task scheduling | Celery Beat |
| **Monitoring** | Task monitoring UI | Flower |
| **Tracing** | Distributed tracing | OpenTelemetry + Jaeger |
| **Metrics** | Application metrics | Prometheus |
| **Real-Time** | WebSocket messaging | Centrifugo v5 |
| **Audit Log** | Compliance tracking | Django signals + middleware |
| **Feature Flags** | Gradual rollouts & A/B testing | Custom service |

---

## Target Architecture

The target is a **modular monolith with satellite services**. Django and
Postgres are the system of record and the only public API. Work with a
different runtime or scaling profile runs in its own process and talks to
Django over an internal contract. Before then, it stays a Django app.

This section records the decisions. A row marked **Trigger** is not built
yet; the trigger says when the decision applies. Do not build the satellite
before the trigger fires.

| # | Decision | Reason | Status |
|---|----------|--------|--------|
| 1 | Modular monolith for the product domain | One transaction boundary, one auth model, one OpenAPI contract, one deploy. Module boundaries keep the option to extract a service later. | Adopted |
| 2 | One public API: Django Ninja at the /api root, no version prefix | Clients see one contract. Internal services sit behind it. No gateway until a second public API exists. | Adopted |
| 3 | Bounded-context Django apps behind service interfaces | `core`, `todos`, `organizations`, `notifications`, `billing`, `files`, `webhooks`, `journeys` and `atlas` own their data. Cross-app calls go through a service, never a controller or another app's models. | Adopted. `scripts/check_architecture.py` enforces the controller case (`CROSS-CTRL`) for top-level apps and the full rule (`CROSS-MODULE`) for engine modules |
| 4 | Module boundaries follow SOLID | One reason to change per controller, service, schema file. Depend on the service interface, not on a concrete collaborator. Extend through a new controller or service, not by editing unrelated apps. Small interfaces beat a general-purpose helper. | Adopted, see [Boundary rules](#boundary-rules) |
| 5 | Transactional outbox in Postgres, published to Valkey Streams (the Redis Streams API) | Apps react to `TodoCompleted`, `SubscriptionChanged`, `NotificationSent` without importing each other. The outbox commits with the domain row, so the event cannot be lost. The consumer reads a stream and is at-least-once. | Trigger: a second app must react to a domain event |
| 6 | FastAPI model service for ML inference and async fan-out | Separate dependencies (PyTorch, model runtimes) and separate scaling. Django calls it over internal HTTP. It never writes Django tables. | Trigger: a model needs a runtime or GPU the API process should not carry |
| 7 | pgvector and recursive CTEs in Postgres, no separate vector or graph database | `core/ai/` already stores embeddings in Postgres and walks the graph with recursive CTEs. Revisit a dedicated store only for a measured need. | Adopted, see [AI_LAYER.md](./AI_LAYER.md) |
| 8 | Rust through PyO3 for hot loops | Python stays the product language. A Rust extension is written only after a profile names the hot loop. | Trigger: a profiled loop dominates a request or task |
| 9 | Stateless API replicas behind a load balancer | JWT auth, cache and task queue live in Valkey, files in object storage. Any replica serves any request, so scale out by adding replicas. | Adopted, see [Performance Considerations](#performance-considerations) |
| 10 | Docker Compose now, K3s at the multi-host trigger | One compose file and one process per container map to Kubernetes Deployments later. | Compose adopted; K3s trigger: more than one host, or zero-downtime deploys |
| 11 | Optional engines for large domains | An engine groups module apps behind service and DTO seams, so a growing domain stays modular inside the monolith. A module never sees another module's models. | Trigger: a domain outgrows one app. See [Engines](#engines-optional-modular-layer) |

### Boundary rules

These rules are what SOLID means in this codebase. Two gates enforce part of
them; the rest is review guidance.

- `scripts/check_architecture.py` (ARCHITECTURE gate) enforces rule 1: models
  and migrations import no controller, service or schema; a repository
  imports no controller, service or schema; a service imports no controller;
  and a controller imports no repository. It also flags a controller that
  imports another app's controller (`CROSS-CTRL`), which is one case of
  rule 5.
- `scripts/check_conventions.py` (CONVENTIONS gate) enforces the controller
  shape in rule 2: `ROUTER_USAGE` requires a class-based `@api_controller`,
  and `CONTROLLER_REG` requires it in `api/urls.py`. `DECORATOR_ORDER` and
  `UNSCOPED_QUERY` support rules 1 and 4.
- One controller per file, one schema file per domain, one service per
  domain, open for extension (rule 3) and depending on the interface (rule 4)
  are review guidance. No gate checks them.

1. **Layers flow one way.** Controller calls service, service calls
   repository, repository calls model. Models import no schema, service or
   controller. Migrations import no controller, service or schema.
2. **One responsibility per file.** One `@api_controller` per file in
   `<app>/controllers/`; one schema file per domain,
   `<app>/schemas/<name>_schema.py`, holding `<Name>Schema`,
   `Create<Name>Schema` and `Update<Name>Schema` together as AGENTS.md
   requires; one service per domain in `<app>/services/`, a plain class or a
   `CRUDService` subclass; one repository per domain in
   `<app>/repositories/` when the domain needs one.
3. **Open for extension.** Add a controller or a service method for new
   behaviour. Do not add a mode flag to an existing handler that switches
   between two behaviours.
4. **Depend on the interface.** A service takes the narrow input it needs
   (a user, a model instance, a plain value), asks its repository for data
   access and returns a model, a DTO or a schema value. A repository returns
   models or querysets inside its own app; an engine module repository
   returns DTOs (see [Engines](#engines-optional-modular-layer)). Neither
   reaches for `request`, a session or a global.
5. **No cross-app writes.** An app reads another app's data through that
   app's service. A domain event replaces a direct call when the caller must
   not wait or must not fail with the writer.

### Extract a service only on a trigger

Extract a module from the monolith only when one of these is true:

- It needs a different scaling profile, such as model inference.
- It needs a runtime or dependency set the API process should not carry.
- It needs a separate failure domain.
- A separate team owns it.

The extraction keeps the API contract. Django remains the public edge and
the system of record. The new service is called over internal HTTP, and its
data is either derived from Postgres or written back through a Django
endpoint. It never writes Django tables directly.

### Engines (optional modular layer)

An engine is a bounded context that groups several module APIs. A concert
booking engine, for example, has an artists module, a tours module and a
booking agents module. Each module has its own API, data and rules. The
engine composes them. Use an engine only when one domain has outgrown one
app: a second module needs the first one's data, and keeping both in one app
would mix two reasons to change. Before that, a plain app is enough.

Generate one with `uv run python manage.py generate_feature engine
--app-name booking --modules artists,tours` (or `dnm add-engine booking
--modules artists,tours`). The layout:

```text
engines/<engine>/
    README.md                     what the engine owns and its seams
    services/<engine>_engine_service.py   cross-module flows
    <module>/                     a normal Django app
        apps.py                   name "engines.<engine>.<module>", label "<engine>_<module>"
        models/ repositories/ dtos/ services/ schemas/ controllers/ admin/ migrations/ tests/
```

- **DTOs.** `<module>/dtos/<name>_dto.py` holds `@dataclass(frozen=True,
  slots=True)` classes with no base class. A DTO imports only the standard
  library and other DTOs. The repository maps a model to a DTO, so a DTO
  never imports a model. Anything that crosses a module boundary is a DTO,
  never a model instance or a queryset.
- **Schemas stay at the HTTP edge.** Request and response schemas extend
  `CamelCaseSchema`. A response schema serializes a DTO by attribute.
- **Seams.** Another module in the same engine imports only a module's
  `services` and `dtos`. Code outside the engine imports only the engine's
  `services` and its modules' `dtos`. The engine service composes module
  services for flows that span modules. `api/urls.py` may import module
  controllers to register them.
- **Data.** A foreign key inside one engine, or to the user model, is
  allowed. Across engines, store the other row's id, not a foreign key, so
  an engine can be extracted on a [trigger](#extract-a-service-only-on-a-trigger).
- **One API.** Each module controller is named `<Engine><Model>Controller`
  (operation ids must be unique) and mounts at `/api/<engine>/<module>/`
  with its own OpenAPI tag. `api/urls.py` registers each controller by name.
  There is no gateway (decision 2).
- **Labels are permanent.** Migrations and content types store the app
  label, so do not rename an engine or a module after its first migration.

The ARCHITECTURE gate enforces the `dtos` layer, the seams (`CROSS-MODULE`),
the layout (`ENGINE-LAYOUT`) and the names (`MODULE-NAME`: an engine or
module must not use a layer name such as `services`, or a top-level app
name such as `todos`).

### Scaling

| Tier | How it scales | First limit |
|------|---------------|-------------|
| Django API | Replicas behind the load balancer | Postgres connections: size the pool, then add PgBouncer |
| Task workers | One queue per workload, replicas per queue | Worker memory and database connections |
| Postgres | Vertical first, then read replicas for read models | Write volume, then partition |
| Valkey | One primary; Sentinel or a managed service for high availability | Memory |
| Centrifugo | Replicas with the Valkey engine | Open connections |

### Kubernetes trigger

| Stage | Platform | Move on when |
|-------|----------|--------------|
| Now | Docker Compose on one host | More than one host, or zero-downtime deploys needed |
| Next | K3s (Helm charts in `deploy/kubernetes/`), Traefik ingress | A second engineer on call, or managed high availability needed |
| Later | Managed Kubernetes (EKS, GKE or DOKS) | Traffic or team size |

Each Compose service maps to one Kubernetes Deployment: one process per
container, config from environment variables, health checks, and no local
disk except the uploaded-file volume.

---

## Application Architecture

### Django App Structure

```
django-ninja-boilerplate/
│
├── api/                          # API Configuration & Utilities
│   ├── settings/                 # Environment-specific settings
│   │   ├── common.py            # Shared settings
│   │   ├── dev.py               # Development overrides
│   │   ├── prod.py              # Production overrides
│   │   └── test.py              # Test settings (SQLite, or PostgreSQL with TEST_DB=postgres)
│   ├── throttling/              # Rate limiting
│   │   ├── limiter.py           # Rate limiter classes
│   │   └── decorators.py        # Throttle decorators
│   ├── utils/                   # HTTP utilities, HTTP client
│   ├── centrifugo.py            # Centrifugo JWT tokens + HTTP client
│   ├── decorators.py            # API decorators
│   ├── exceptions.py            # Custom exceptions
│   ├── middleware.py            # Request/Response middleware
│   └── urls.py                  # URL routing
│
├── core/                         # Core Application (Users/Auth)
│   ├── controllers/             # API Controllers
│   │   ├── auth_controller.py   # JWT authentication
│   │   ├── centrifugo_controller.py # Real-time token endpoints
│   │   ├── users_controller.py  # User management
│   │   └── otp_controller.py    # OTP/Magic link auth
│   ├── audit/                   # Audit logging system
│   │   ├── models.py            # AuditLog model
│   │   ├── middleware.py        # Request logging
│   │   ├── signals.py           # Model change tracking
│   │   └── decorators.py        # @audit_action
│   ├── features/                # Feature flags
│   │   ├── models.py            # FeatureFlag model
│   │   ├── service.py           # Flag evaluation
│   │   └── middleware.py        # Request flag attachment
│   ├── observability/           # Monitoring & tracing
│   │   ├── tracing.py           # OpenTelemetry setup
│   │   ├── metrics.py           # Prometheus metrics
│   │   ├── logging.py           # Structured logging
│   │   └── health.py            # Health checks
│   ├── tasks/                   # Task management
│   │   ├── base.py              # ProgressTask, CriticalTask
│   │   ├── progress.py          # Progress tracking
│   │   ├── dlq.py               # Dead Letter Queue
│   │   └── scheduler.py         # Periodic tasks
│   ├── models/                  # Django models
│   ├── schemas/                 # Request/Response schemas
│   ├── services/                # Business logic
│   └── tests/                   # Unit tests
│
├── todos/                        # Example Feature App
│   ├── controllers/             # Todo API controllers
│   ├── models/                  # Todo model
│   ├── schemas/                 # Todo schemas
│   └── tests/                   # Todo tests
│
└── cli/                          # CLI Tool (separate package)
    └── src/django_ninja_matt/
        ├── commands/            # CLI commands
        └── generators/          # Project generators
```

### Optional apps: organizations, notifications, billing, files and webhooks

These apps are off by default. Each app has a flag in
`api/settings/common.py`. The flag adds the app to `INSTALLED_APPS`, and
`api/urls.py` registers its controllers only when the flag is on. While an app
is off, its test module skips at collection, so `pytest notifications` reports
a skip instead of a collection error.

The `todos` app is the exception: `TODOS_ENABLED` defaults to `true` because it is the example app. Set it to `false` to remove the app, its routes, its MCP tools, and its tests.

| Setting | Default | Purpose |
|---|---|---|
| `TODOS_ENABLED` | `true` | Installs `todos`, registers /api/todos/, and its MCP tools. The example app; on by default. |
| `ORGANIZATIONS_ENABLED` | `false` | Installs `organizations` and registers /api/organizations/. |
| `NOTIFICATIONS_ENABLED` | `false` | Installs `notifications` and registers /api/notifications/. |
| `BILLING_ENABLED` | `false` | Installs `billing` and registers /api/billing/, including the Stripe webhook receiver. |
| `FILES_ENABLED` | `false` | Installs `files` and registers /api/files/. |
| `FILES_MAX_UPLOAD_BYTES` | `10485760` | Largest accepted upload, in bytes. |
| `FILES_ALLOWED_CONTENT_TYPES` | JPEG, PNG, GIF, WebP, PDF | Accepted content types. |
| `WEBHOOKS_ENABLED` | `false` | Installs `webhooks` and registers /api/webhooks/. |
| `WEBHOOKS_ALLOW_HTTP` | `false` | Accepts `http://` webhook URLs outside `DEBUG`. |

To turn on an app:

1. Set the flag to `true` in `.env`.
2. Run `uv run python manage.py migrate`.
3. Run the app tests with every flag on: `just test-optional`. The
   TEST-OPTIONAL gate runs all five suites; while a flag is off its tests skip.

#### Webhook SSRF protection

Webhook URLs are user input, and the server sends requests to them.
`webhooks/ssrf.py` checks each URL when a user creates or updates a webhook,
and again before each delivery:

- Only `https` is accepted. `http` is accepted only when `DEBUG` or
  `WEBHOOKS_ALLOW_HTTP` is on. URLs with credentials are rejected.
- The host is resolved one time. The URL is rejected if any resolved address
  is private, loopback, link-local (including `169.254.169.254`), multicast,
  reserved, unspecified, or not globally routable. IPv4 addresses inside
  IPv4-mapped, 6to4, Teredo, and NAT64 IPv6 addresses are checked too.
- The request connects to the checked address. The `Host` header and TLS SNI
  keep the original hostname, so certificate checks still use the hostname
  and a DNS rebind cannot change the target.
- Redirects are not followed. Proxy environment variables are ignored. The
  connect timeout is 5 seconds and the request timeout is 10 seconds. Delivery
  stores at most 64 KiB of the response body.
- A blocked delivery records the error and does not retry. A DNS failure
  retries with backoff.

Residual risks:

- A public address that forwards traffic to your internal network is not
  detected. Add an egress firewall or an egress proxy for defense in depth.
- The receiver sees your server's public IP address.
- Stored webhook headers are sent as-is, except `Host`.

#### File upload validation

- The content type must be in `FILES_ALLOWED_CONTENT_TYPES` and must have a
  known magic-byte signature. SVG, HTML, and other active content are never
  accepted.
- The server generates the storage key:
  `users/<owner id>/<folder>/<random hex><extension>`. The client filename is
  never part of the key. The model keeps a sanitized display name in
  `filename` and the raw name in `metadata["original_filename"]`.
- With S3, the presigned POST enforces `content-length-range` (1 byte to
  `FILES_MAX_UPLOAD_BYTES`) and the exact `Content-Type`. The confirm step
  reads the object metadata and the first bytes. It rejects and deletes an
  object with a wrong size, type, or signature. The stored size replaces the
  size that the client reports.
- Without S3 (local development), the local-upload endpoint reads at most
  `FILES_MAX_UPLOAD_BYTES + 1` bytes, checks the magic bytes against the
  declared type, and writes only inside `MEDIA_ROOT`. `MEDIA_ROOT` is
  separate from `STATIC_ROOT`.

Residual risks:

- A magic-byte check does not prove that a file is safe. A polyglot file can
  pass. Scan uploads for malware if users share files.
- `is_public=true` uploads use the `public-read` ACL. Turn this off if your
  bucket must stay private.
- Serve user files from a separate domain (the S3 bucket or a CDN), not from
  the API origin.

### Request Flow

```mermaid
sequenceDiagram
    participant C as Client
    participant N as Nginx Proxy
    participant G as Gunicorn Worker
    participant M as Django Middleware
    participant V as Controller (View)
    participant S as Service Layer
    participant DB as Database / Cache

    C->>N: HTTP Request
    N->>G: Forward
    G->>M: Process request
    M->>V: Route to controller
    V->>S: Delegate logic
    S->>DB: Query / Mutate
    DB-->>S: Result
    S-->>V: Domain object
    V-->>M: HTTP Response
    M-->>G: Process response
    G-->>N: Forward
    N-->>C: HTTP Response
```

### Layer Responsibilities

```mermaid
graph TB
    subgraph Presentation["Presentation Layer"]
        Controllers["Controllers<br/>(API Routes)"]
        Schemas["Schemas<br/>(Validation)"]
        Decorators["Decorators<br/>(Auth/Logging)"]
    end

    subgraph Business["Business Layer"]
        Services["Services<br/>(Business Logic)"]
        Validators["Validators<br/>(Domain Rules)"]
        Utils["Utils<br/>(Helpers)"]
    end

    subgraph Data["Data Layer"]
        Repositories["Repositories<br/>(Data Access)"]
        Models["Models<br/>(ORM Entities)"]
        Managers["Managers<br/>(Custom Queries)"]
        QuerySets["QuerySets<br/>(Filtering)"]
    end

    Presentation --> Business --> Data
    Services --> Repositories
```

---

## Controller and service flow

The registered todo controller uses a service for data access. Other todo
controllers under `todos/controllers/` illustrate alternate patterns, but the
registered controller is the production example.

```mermaid
graph LR
    REQ["HTTP request"] --> AUTH["JWTAuth"]
    AUTH --> CTRL["TodoController"]
    CTRL --> SERVICE["TodoService"]
    SERVICE --> ORM["Django ORM"]
    CTRL --> RESP["HTTP response"]
    CTRL --> ERR["Shared API exception handlers"]
```

Declare protected controllers with `auth=JWTAuth()`. Declare public operations
with `auth=None`. Put `@http_*` first, followed by `@log_api_call()` when you
need request logging. Use `@paginate(PageNumberPaginationExtra)` for a paged
list and declare `PaginatedResponseSchema[ItemSchema]` as its response.
Register exception handlers once in `api/urls.py`; do not import a
per-operation exception decorator.

---

## Docker Architecture

### Multi-Stage Build Process

```mermaid
graph TB
    subgraph Stage1["Stage 1: Builder (~800MB)"]
        S1["python:3.13-slim<br/>• Install build tools (gcc, build-essential)<br/>• Install uv package manager<br/>• Create virtual environment<br/>• Install Python dependencies"]
    end

    subgraph Stage2["Stage 2: Production (~250MB)"]
        S2["python:3.13-slim<br/>• Runtime libraries only (libpq5, curl)<br/>• Virtual environment from builder<br/>• Application code<br/>• Non-root user (security)<br/>• Health checks"]
    end

    Stage1 -->|"COPY /opt/venv"| Stage2
```

### Docker Compose Services

```mermaid
graph TB
    subgraph Dev["docker-compose.yml (Development)"]
        DB[("PostgreSQL<br/>:5432")]
        REDIS[("Valkey<br/>:6379")]
        DJANGO["Django API<br/>:8000"]
        CENT["Centrifugo<br/>:8800<br/>(realtime profile)"]
        WORKER["Celery Worker<br/>(celery profile)"]
        BEAT["Celery Beat<br/>(celery profile)"]
        FLOWER["Flower<br/>:5555<br/>(monitoring profile)"]

        DJANGO --> DB
        DJANGO --> REDIS
        WORKER --> REDIS
        BEAT --> REDIS
        FLOWER --> REDIS
        CENT --> REDIS
    end

    subgraph Prod["docker-compose.yml (prod profile) (Production)"]
        NGINX["Nginx<br/>:80 (TLS at edge)"]
        DJPROD["Django<br/>:8000"]
        CENTPROD["Centrifugo<br/>(WebSocket)"]
        STATIC["Static Files"]
        DBPROD[("PostgreSQL")]
        REDPROD[("Valkey")]
        CELPROD["Celery Workers"]

        NGINX -->|"/api/"| DJPROD
        NGINX -->|"/centrifugo/connection/websocket"| CENTPROD
        NGINX -->|"/static/"| STATIC
        DJPROD --> DBPROD & REDPROD & CELPROD
    end
```

### Dockerfile Variants

| Dockerfile | Use Case | Base Image | Size | Features |
|------------|----------|------------|------|----------|
| `Dockerfile` | Production | python:3.13-slim | ~250MB | Multi-stage, health checks, security |
| `deploy/docker/Dockerfile.single` | PaaS | python:3.13-slim | ~250MB | Single container, health checks |

---

## Database Schema

### Entity Relationship Diagram

```mermaid
erDiagram
    User {
        UUID id PK
        string email
        string username
        string password_hash
        string first_name
        string last_name
        boolean is_active
        boolean is_staff
        boolean is_verified
        json metadata
        datetime created_at
        datetime updated_at
    }

    Todo {
        UUID id PK
        UUID user_id FK
        string title
        text description
        boolean completed
        string priority
        boolean is_active
        datetime deleted_at
        UUID created_by FK
        UUID updated_by FK
        UUID deleted_by FK
        json metadata
        datetime created_at
        datetime updated_at
    }

    OTP {
        UUID id PK
        UUID user_id FK
        string code
        string token
        string purpose
        string delivery_method
        datetime expires_at
        boolean is_used
        int attempts
        int max_attempts
        datetime created_at
    }

    User ||--o{ Todo : "has many"
    User ||--o{ OTP : "has many"
```

---

## API Design

### Versioning

The API mounts exactly once, at /api/, and paths carry no version. The
unversioned surface is v1: it does not move when the project release
version changes, and /api/v1/ is not mounted. /api/v2/ is the first
prefixed version, and it appears only when a breaking change ships beside
/api/; /api/ stays v1. The inactive versioning module and its switch were
removed in 1.13.0 and are not coming back.

`tests/contract/test_route_access.py` asserts that the /api/v1/ and
/api/v2/ prefixes return 404, and `tests/contract/test_openapi_contract.py`
asserts that no versioned path reaches the OpenAPI document.

`info.version` in the OpenAPI document is the release version read from
the `VERSION` file. It identifies the build that produced the schema, not
the route version.

### Endpoint Structure

```
/api/
├── /health/                    # Health check
│   └── GET                     # → HealthResponse
│
├── /auth/                      # Authentication
│   ├── /login/                 # POST → TokenResponse
│   ├── /logout/                # POST → MessageResponse
│   ├── /register/              # POST → UserResponse
│   ├── /refresh/               # POST → TokenResponse
│   └── /otp/                   # OTP Authentication
│       ├── /request/           # POST → OTPResponse
│       └── /verify/            # POST → TokenResponse
│
├── /users/                     # User Management
│   ├── GET                     # List users (admin)
│   ├── /me/                    # GET → Current user
│   └── /{id}/                  # GET/PUT/DELETE
│
├── /realtime/                  # Centrifugo Real-Time
│   ├── /connection-token/      # POST → ConnectionTokenResponse
│   └── /subscription-token/    # POST → SubscriptionTokenResponse
│
└── /todos/                     # Example Resource
    ├── GET                     # List (paginated)
    ├── POST                    # Create
    └── /{id}/
        ├── GET                 # Retrieve
        ├── PUT                 # Update
        └── DELETE              # Delete
```

### Response Patterns

```python
# Success Response
{
    "items": [...],           # For lists
    "meta": {                 # Pagination metadata
        "current_page": 1,
        "per_page": 20,
        "total_items": 100,
        "total_pages": 5
    }
}

# Error Response
{
    "error": "Error message",
    "code": "ERROR_CODE",
    "details": {...}          # Optional
}
```

---

## Authentication Flow

### JWT Authentication

```mermaid
sequenceDiagram
    participant C as Client
    participant API as API
    participant DB as Database

    C->>API: POST /auth/login {email, password}
    API->>DB: Verify credentials
    DB-->>API: User found
    API-->>C: {token, refresh, user}

    C->>API: GET /api/resource<br/>Authorization: Bearer {jwt}
    API->>API: Validate JWT, extract user_id
    API->>DB: Fetch data
    DB-->>API: Data
    API-->>C: {data}
```

### OTP / Magic Link Flow

```mermaid
sequenceDiagram
    participant C as Client
    participant API as API
    participant R as Valkey
    participant E as Email Service

    C->>API: POST /auth/otp/request {email}
    API->>R: Generate & store OTP with TTL
    API->>E: Send OTP email
    API-->>C: {success: true}

    C->>API: POST /auth/otp/verify {email, code}
    API->>R: Verify OTP
    R-->>API: Valid
    API-->>C: {success, message, access, refresh, user}
```

---

## Background Tasks

### Celery Architecture

```mermaid
graph TB
    subgraph Producers
        DJANGO["Django API<br/>(Producer)"]
    end

    BROKER[("Valkey<br/>Broker")]
    RESULTS[("Valkey<br/>Result Store")]

    subgraph Workers
        WORKER["Celery Worker<br/>(Consumer)"]
    end

    BEAT["Celery Beat<br/>(Scheduler)<br/>• Daily tasks<br/>• Cleanup jobs<br/>• Reports"]

    FLOWER["Flower<br/>(Monitoring)<br/>• Task status<br/>• Worker stats<br/>• Queue depth"]

    DJANGO -->|"task.delay()"| BROKER
    BROKER -->|"consume"| WORKER
    WORKER -->|"store result"| RESULTS
    BEAT -->|"schedule"| BROKER
    FLOWER -.->|"monitor"| BROKER
```

---

## Deployment Options

### Decision Tree

```mermaid
graph TB
    START["Choose Deployment"]

    SIMPLE["Simple?<br/>(1-2 devs)"]
    MANAGED["Managed?<br/>(PaaS)"]
    ENTERPRISE["Enterprise?<br/>(K8s)"]

    DOCKER["Docker Compose"]
    PAAS["Railway<br/>Render<br/>Fly.io"]
    K8S["Kubernetes<br/>Helm"]

    START --> SIMPLE & MANAGED & ENTERPRISE
    SIMPLE --> DOCKER
    MANAGED --> PAAS
    ENTERPRISE --> K8S
```

### Deployment Comparison

| Feature | Docker Compose | PaaS | Kubernetes |
|---------|---------------|------|------------|
| **Complexity** | Low | Low | High |
| **Scaling** | Manual | Auto | Auto |
| **Cost** | Fixed server | Pay-per-use | Variable |
| **Control** | Full | Limited | Full |
| **Setup Time** | Minutes | Minutes | Hours |
| **Best For** | Dev/Small prod | Startups | Enterprise |

### Kubernetes Architecture

```mermaid
graph TB
    subgraph K8S["Kubernetes Cluster"]
        INGRESS["Ingress Controller<br/>(nginx-ingress / traefik)"]

        SVC["Service<br/>django-ninja-stack-app"]

        subgraph Pods["Django Pods"]
            P1["Pod 1"]
            P2["Pod 2"]
            PN["Pod N"]
        end

        HPA["HPA (Autoscaler)<br/>min: 2, max: 10 replicas<br/>CPU: 70%, Memory: 80%"]

        PG[("PostgreSQL<br/>StatefulSet<br/>• PVC storage<br/>• Secrets")]
        REDIS[("Valkey<br/>StatefulSet<br/>• PVC storage<br/>• Secrets")]
        CELERY["Celery Worker<br/>Deployment<br/>• Replicas: 3<br/>• Resources"]
    end

    INGRESS --> SVC --> Pods
    HPA -.->|"scale"| Pods
    P1 & P2 & PN --> PG & REDIS
    CELERY --> REDIS
```

---

## Performance Considerations

### ASGI server

Production runs `gunicorn api.asgi:application` with
`uvicorn_worker.UvicornWorker`. `gunicorn.conf.py` holds every setting, so
the Dockerfile, Compose, `Dockerfile.single`, Railway and k3s all run the same
command. Tune it with environment variables:

| Variable | Default | Effect |
|----------|---------|--------|
| `GUNICORN_WORKERS` | `3` | Worker processes. Start at one or two per CPU core. |
| `GUNICORN_TIMEOUT` | `120` | Seconds before Gunicorn restarts a stuck worker. |
| `PORT` | `8000` | Bind port. The image health checks probe the same port. |

Gunicorn plus uvicorn workers was chosen over Granian because it keeps the
process manager this project already ran (graceful reload, `max_requests`
recycling, the same logging) and changes only the worker class. Granian would
replace both and add a Rust server with its own flags and logging.

Sync Ninja views still work: Django wraps each request in a
`ThreadSensitiveContext`, so its sync code runs in a thread of its own. With
Valkey up, 2 workers answered 360 concurrent readiness requests and held 8
database connections (`DB_POOL_MAX_SIZE=4`). With Valkey down, readiness calls
finished about 9.4 s apart, so something on the cache-check path (the cache
client or the executor) serialized them; that is not yet traced.

Streaming responses must use async iterators under ASGI. Django drains a sync
iterator with `list()` before it sends a byte, which is why
`core/sse/views.py` picks `sse_stream_async` under ASGI.

### Database connection pool

Django 5.2 pools connections with psycopg 3 (`OPTIONS["pool"]`). psycopg2
ignores that option. The settings in `api/settings/common.py`:

| Variable | Default | Effect |
|----------|---------|--------|
| `DB_POOL_ENABLED` | `true` | Turn the pool off for forked task workers. |
| `DB_POOL_MIN_SIZE` | `2` | Connections each process keeps open. |
| `DB_POOL_MAX_SIZE` | `10` | Hard cap per process. |
| `DB_POOL_TIMEOUT` | `10` | Seconds a request waits for a free connection, then fails. |

`CONN_MAX_AGE` is `0`: Django raises `ImproperlyConfigured` when a pool is
combined with persistent connections. `CONN_HEALTH_CHECKS = True` stays valid:
with a pool it makes the pool check each connection before it hands it out.

Each process owns one pool. Size it against Postgres `max_connections`
(default 100):

```
web peak     = GUNICORN_WORKERS x DB_POOL_MAX_SIZE       (x replicas)
replica peak = the same again, only when code reads via the "replica" alias
worker peak  = task worker processes x 1                 (pool disabled)
total        = web peak + replica peak + worker peak + migrations/admin
```

The replica pool counts against the primary while `DATABASE_REPLICA_URL` is
unset, and against the replica when it is set. Routing alone never opens it.

Defaults in the prod Compose stack:

```
  4 Gunicorn workers x 10 = 40
  Celery concurrency 4 + beat 1 = 5
  total about 45 of 100
```

Do not set `preload_app` in `gunicorn.conf.py`. The pool must be created
after the fork, in each worker.

Task workers fork after Django loads, so an inherited open pool would share
sockets between processes. Every task worker service in `docker-compose.yml`
sets `DB_POOL_ENABLED=false`. Celery, Huey, django-rq and Dramatiq workers ran
the database cleanup tasks with that setting; Celery prefork also ran them
with the pool on.

| Backend | Process model | With a pool |
|---------|---------------|-------------|
| Celery prefork | Forks children | Safe on Celery 5.6.1+: the Django fixup closes the pool in each child and after every task, so it opens `min_size` connections per task for nothing. |
| django-q2 | Sentinel forks and re-forks workers; it calls `connections.close_all()` first, which returns connections to the pool but leaves the pool open | Unsafe: children inherit the parent's open pool. |
| django-rq | Forks a work horse per job | Wasteful: each job opens a new pool. |
| Dramatiq | Worker processes, each with threads (`--processes 1 --threads 4`) | Not tested with the pool; kept off. |
| Huey | Threads in one process | Safe, but kept off for one rule across workers. |

pgvector needs no registration for the ORM. `pgvector.django.VectorField`
converts values itself: an insert and an `L2Distance` query work on psycopg 3
with the pool on. Call `pgvector.psycopg.register_vector` only for raw psycopg
connections.

The opt-in AI layer (`ai` extra, `core/ai/`) uses this path: see
[AI_LAYER.md](./AI_LAYER.md).

#### Read replica

Reads go to `default` unless the caller opts in and `DATABASE_REPLICA_URL` is
set. Wrap the work in `core.db_routing.read_replica()`:

```python
from core.db_routing import read_replica

with read_replica():
    rows = list(Todo.objects.all())  # reads from "replica"
```

`Model.objects.using("replica")` is the per-queryset alternative. Writes always
use `default`, `ReplicaRouter.allow_migrate` refuses `replica`, and a relation
between a `default` row and a `replica` row is allowed.

With the URL unset the alias is a copy of `default`, so routing alone never
opens a second pool. `replica_database()` sets `TEST["MIRROR"] = "default"`,
so the test run creates one database, not two. Under the sqlite test settings
that mirror shares the default connection's file, so a test that sets
`DATABASE_REPLICA_URL` and reads through `replica` inside a transaction can
hit sqlite's table lock; run it with `TEST_DB=postgres`.

Each alias owns its own psycopg pool, created on first use. A process that
reads through `replica` can hold `DB_POOL_MAX_SIZE` more connections: to the
primary while the URL is unset, to the replica once it is set.
