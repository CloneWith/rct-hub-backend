.PHONY: verify dev test test-integration test-redis-integration lint build run docker-up docker-down initdb initdb-seed initdb-drop initdb-admin generate fixtures matchlab matchmock graphql-compat deploy-build deploy-up deploy-up-backend deploy-up-frontend deploy-down deploy-restart deploy-logs deploy-tail deploy-shell deploy-backup deploy-ps

# Load environment variables from .env if it exists
ifneq (,$(wildcard .env))
	include .env
	export
endif

PORT ?= 8080

verify:
	go run ./tools/verify

build:
	go build -o ./bin/server ./cmd/server

run:
	go run ./cmd/server

dev: docker-up
	$(MAKE) initdb
	go run ./cmd/server

test:
	go test ./...

test-integration:
	@test -n "$(MONGODB_TEST_URI)" || (echo "MONGODB_TEST_URI is required" && exit 1)
	go test -race -count=1 -run '^TestMongoIntegration' -v ./internal/persistence

test-redis-integration:
	@test -n "$(REDIS_TEST_ADDR)" || (echo "REDIS_TEST_ADDR is required" && exit 1)
	go test -race -count=1 -run '^TestRedisIntegration' -v ./internal/irc

lint:
	go vet ./...
	@if command -v staticcheck >/dev/null 2>&1; then staticcheck ./...; fi

docker-up:
	docker compose up -d --wait

docker-down:
	docker compose down

initdb:
	go run ./cmd/initdb

initdb-seed:
	go run ./cmd/initdb -seed

initdb-drop:
	go run ./cmd/initdb -drop -seed

# 初始化数据库并创建管理员用户
# 用法: make initdb-admin ADMIN_ID=12345 ADMIN_NAME=myadmin
initdb-admin:
	go run ./cmd/initdb -admin-id=$(ADMIN_ID) -admin-name=$(ADMIN_NAME)

# GraphQL 代码生成 (gqlgen)
generate:
	go run github.com/99designs/gqlgen generate

fixtures:
	go run ./tools/matchfixtures

matchlab:
	go run ./tools/matchlab

matchmock:
	go run ./tools/matchmock

graphql-compat:
	go run ./tools/graphqlcompat

# -----------------------------------------------------------------------------
# Production deployment (Aliyun ECS)
# Use these targets when MongoDB/Redis come from ApsaraDB and the backend
# runs as a single container behind nginx. Configuration lives in
# deploy/env/backend.env (never committed).
# -----------------------------------------------------------------------------
DEPLOY_COMPOSE ?= docker compose -f docker-compose.deploy.yml --env-file deploy/env/backend.env

deploy-build:
	$(DEPLOY_COMPOSE) build

deploy-up:
	$(DEPLOY_COMPOSE) up -d
	@echo "→ run \`make deploy-tail\` to follow logs"
	@echo "→ run \`make deploy-ps\` to see container status"

deploy-up-backend:
	$(DEPLOY_COMPOSE) up -d backend

deploy-up-frontend:
	$(DEPLOY_COMPOSE) up -d frontend

deploy-down:
	$(DEPLOY_COMPOSE) down

deploy-restart:
	$(DEPLOY_COMPOSE) restart

deploy-logs:
	$(DEPLOY_COMPOSE) logs --tail=200

deploy-tail:
	$(DEPLOY_COMPOSE) logs -f

deploy-shell:
	docker exec -it rcthub-backend /bin/sh || true

deploy-backup:
	bash deploy/scripts/backup.sh

deploy-ps:
	$(DEPLOY_COMPOSE) ps
