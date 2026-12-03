#!/usr/bin/env bash
# Требуется локальный PostgreSQL (psql). Запуск: ./supabase/tests/run.sh
# База t создаётся заново; роль с правом createdb (например, postgres).
set -e
cd "$(dirname "$0")"
psql -q -d postgres -c 'drop database if exists cafe_test' -c 'create database cafe_test'
psql -q -d cafe_test -v ON_ERROR_STOP=1 -f shim.sql -f ../migrations/001_init.sql -f ../migrations/002_features.sql 2>&1 | grep -vE 'WARNING|HINT' || true
psql -q -d cafe_test -f security_test.sql 2>&1 | tee /tmp/cafe_test.log | grep -E 'PASS|FAIL|==|ERROR'
if grep -q FAIL /tmp/cafe_test.log; then echo '❌ Есть упавшие проверки'; exit 1; else echo "✅ Все проверки пройдены ($(grep -c PASS /tmp/cafe_test.log))"; fi
