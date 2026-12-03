# Внедрение и откат перехода на ЮKassa

Серверную часть публикует команда после согласования. Инструкция относится к deployment на базе кода коллег с ревизией `0015_plan_grants`. При полном внедрении мигратор `prod-account-migrate` применяет `0016_yookassa_orders`, затем обновляются `prod-account-api` и `prod-app-api`. Второй образ содержит существующую административную панель и проверку её ответа с новым источником. Android выпускается отдельно. Действующий nginx уже передаёт `/id/` в account API, PostgreSQL продолжает обслуживать прежний кластер. [Производственная схема](../deploy/production-vds/README.md) · [Compose](../deploy/production-vds/compose.production.yml)


## Перед применением

1. Сверить утверждённый SHA, существующие ссылки на образы, прежний каталог релиза и фактическую ревизию Alembic. Выгрузить PostgreSQL с правами только владельца. Проверить бэкап восстановлением в изолированной БД. Сохранить настройки и прежние образы, не выводя секреты в журнал.
2. Для базы с `0015_plan_grants` использовать прямой переход. Для более раннего снимка команды сначала проверить отдельную цепочку обновления до 0015 и миграцию на копии.
3. Если `alembic_version` содержит `0012_yookassa_orders`, или новые таблицы уже существуют, остановить этот порядок. Статус прошлой ревизии на внешних БД неизвестен. Сравнить старую и новую схемы и снять отдельный дамп заказов, возвратов и их владельцев. Если таблицы доказанно пусты, команда может одобрить откат **прошлой** версией мигратора до 0011 и затем полный проход 0012–0016. Если есть операции, нужен перенос со сверкой ID и истории в отдельной среде. Автоматически менять номер ревизии, пересоздавать таблицы или удалять строки нельзя.

## Команды для согласованного релиза

Взять `APPROVED_SHA` из одобренного релиза. Сохранить `PREVIOUS_ACCOUNT_IMAGE` и `PREVIOUS_APP_IMAGE` из действующего конфигурационного файла, предпочитая immutable digest. При локальных образах ниже используются теги с полным SHA. Готовые ссылки с digest ставятся до миграции при выпуске через реестр. Сохранение новых значений в защищённом env-файле — после проверок.

```bash
set -euo pipefail
umask 077
: "${APPROVED_SHA:?указать согласованный полный SHA}"
: "${PREVIOUS_ACCOUNT_IMAGE:?указать текущий образ account API}"
: "${PREVIOUS_APP_IMAGE:?указать текущий образ app API}"
export RELEASE="/opt/pd-account-prod/releases/$APPROVED_SHA"
test "$(git -C "$RELEASE" rev-parse HEAD)" = "$APPROVED_SHA"

compose=(
  docker compose
  --project-directory "$RELEASE/deploy/account-beta-test"
  --env-file /etc/pd-account-prod/account-prod.env
  -f /opt/pd-account-prod/deploy/compose.production.yml
  -f /opt/pd-account-prod/deploy/compose.operator.yml
)
"${compose[@]}" config --services
"${compose[@]}" ps prod-postgres prod-account-api prod-app-api
backup="$(mktemp "$HOME/pd-account-pre-yookassa-v2.XXXXXX.dump")"
"${compose[@]}" exec -T prod-postgres sh -ec \
  'PGPASSWORD="$POSTGRES_PASSWORD" exec pg_dump -U "$POSTGRES_USER" -d "$POSTGRES_DB" -Fc' >"$backup"
test -s "$backup"
"${compose[@]}" exec -T prod-postgres pg_restore -l <"$backup" >/dev/null

revision=$("${compose[@]}" exec -T prod-postgres sh -ec \
  'PGPASSWORD="$POSTGRES_PASSWORD" exec psql -XAt -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" -d "$POSTGRES_DB" -c "SELECT version_num FROM alembic_version"')
test "$revision" = 0015_plan_grants

export PROD_ACCOUNT_IMAGE="pdis-account-api:prod-$APPROVED_SHA"
export PROD_APP_IMAGE="pdis-app-api:prod-$APPROVED_SHA"
"${compose[@]}" -f /opt/pd-account-prod/deploy/compose.build.yml build prod-account-api prod-app-api
"${compose[@]}" run --rm --no-deps prod-account-migrate
"${compose[@]}" up -d --wait --wait-timeout 120 --no-build --no-deps --force-recreate prod-account-api
curl -fsS http://127.0.0.1:18201/ready
"${compose[@]}" up -d --wait --wait-timeout 120 --no-build --no-deps --force-recreate prod-app-api
curl -fsS https://pdis.arbuz.lol/health >/dev/null
curl -fsS https://pdis.arbuz.lol/id/.well-known/jwks.json >/dev/null
"${compose[@]}" exec -T prod-account-api python -m alembic current
```

Перед запуском проверить, что операторская конфигурация оставляет `YOOKASSA_MODE=off`. Убедиться в чтении лимитов V3, входе и актуальном статусе старой подписки. В панели проверить выдачу, отображение истории и отзыв на выделенном аккаунте. Новый публичный маршрут должен возвращать 401 без сессии и 503 с сессией при выключенной оплате. У старого APK проверить вход и действующий доступ.

## Откат

Сохранить схему и вернуть предыдущие образы. Для совместимой базы 0016 откат образов не требует удаления таблиц.

```bash
PROD_ACCOUNT_IMAGE="$PREVIOUS_ACCOUNT_IMAGE" PROD_APP_IMAGE="$PREVIOUS_APP_IMAGE" \
  "${compose[@]}" up -d --wait --wait-timeout 120 --no-build --no-deps --force-recreate prod-account-api prod-app-api
curl -fsS http://127.0.0.1:18201/ready
curl -fsS https://pdis.arbuz.lol/health >/dev/null
```

Если требуется вернуть ровно 0015, сначала сохранить и сверить новые таблицы. Команду на удаляющую часть выполняет новый мигратор после согласования. Старый мигратор не знает идентификатора 0016. После downgrade проверить права, вход, квоты и историю выдач.

```bash
"${compose[@]}" run --rm --no-deps prod-account-migrate \
  python -m alembic downgrade 0015_plan_grants
```

Для подключения пробного магазина нужен отдельный релиз адаптера и отдельное окружение. Рабочих ключей в эту ветку не добавляют. [Платёжный контур](YOOKASSA_MIGRATION.md)
