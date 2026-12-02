# Как обновить серверную часть после согласования

Публикация ветки сама по себе обновления VDS не требует. Если команда решит внедрить весь подготовленный контур, пересобрать **только prod-account-api**, применить **0012_yookassa_orders** через **prod-account-migrate** и пересоздать **prod-account-api**. Android выпускается отдельно для показа цен. Текущая схема nginx уже передаёт `/id/` в account-server. Обновление `prod-app-api`, перезапуск PostgreSQL и правка nginx для этого выпуска не нужны. [Описание production](../deploy/production-vds/README.md) · [Compose](../deploy/production-vds/compose.production.yml) · [Маршрутизация](../deploy/production-vds/nginx/pd-account-prod.conf)

Уже установленные APK продолжат читать прежний контракт аккаунтов. Новый экран также работает со старым account-server: показывает цены из APK, а кнопку оплаты завершает сообщением о недоступности. Выкатить только Android можно отдельно, если команда согласует видимый предварительный экран.

## Перед обновлением

- Использовать согласованный SHA ветки, а не движущийся указатель. Проверить его в каталоге релиза. Ниже `APPROVED_SHA` и `PREVIOUS_ACCOUNT_IMAGE` задаёт оператор. Второе значение берётся из действующей конфигурации, включая digest, если он используется. Отдельно сохранить прежний путь `RELEASE`, файлы Compose и конфигурацию среды с правами доступа владельца. Секреты не копировать в Git или лог.
- Убедиться, что именно этот Compose обслуживает действующий VDS. Проверить значения имён контейнеров командами `config --services` и `ps`. Пути взяты из штатной обёртки `compose.sh`.
- Снять резервную копию PostgreSQL, проверить, что её читает `pg_restore`, и испытать восстановление в отдельной БД. Откат образа понадобится даже при успешной миграции. Старые ключи аккаунтов и RuStore оставить на местах, с прежними правами.

```bash
set -euo pipefail
umask 077
: "${APPROVED_SHA:?задать согласованный полный SHA}"
: "${PREVIOUS_ACCOUNT_IMAGE:?задать действующий образ account-server}"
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
backup="$(mktemp "$HOME/pd-account-pre-yookassa.XXXXXX.dump")"
"${compose[@]}" exec -T prod-postgres sh -ec \
  'PGPASSWORD="$POSTGRES_PASSWORD" exec pg_dump -U "$POSTGRES_USER" -d "$POSTGRES_DB" -Fc' >"$backup"
test -s "$backup"
"${compose[@]}" exec -T prod-postgres pg_restore -l <"$backup" >/dev/null
sha256sum "$backup"
```

## Сборка, миграция и проверка

Штатный `build-images` собирает оба образа. Для этой ветки использовать тот же build overlay с одним сервисом. В примере применяется локальный тег с полным SHA. Если команда выпускает образы через реестр, подставить полученный immutable reference с digest до миграции. Постоянную ссылку на образ в env-файле обновить штатным способом после проверок. На время команды переменная среды переопределяет текущее значение. Конфигурация развернутого production оставляет `YOOKASSA_MODE=off` и прежний жизненный цикл RuStore.

```bash
export PROD_ACCOUNT_IMAGE="pdis-account-api:prod-$APPROVED_SHA"
"${compose[@]}" -f /opt/pd-account-prod/deploy/compose.build.yml build prod-account-api
docker image inspect "$PROD_ACCOUNT_IMAGE" --format '{{.Id}}'

# Прочитать текущую ревизию. Для этого перехода ожидается 0011_community_roles_rewards.
"${compose[@]}" exec -T prod-postgres sh -ec \
  'PGPASSWORD="$POSTGRES_PASSWORD" exec psql -XAt -U "$POSTGRES_USER" -d "$POSTGRES_DB" -c "SELECT version_num FROM alembic_version"'

# Одноразовая служба применяет Alembic и сверяет права по новому контракту.
"${compose[@]}" run --rm --no-deps prod-account-migrate
"${compose[@]}" up -d --no-deps --no-build --force-recreate prod-account-api
"${compose[@]}" ps prod-account-api prod-app-api
curl -fsS http://127.0.0.1:18201/ready
curl -fsS https://pdis.arbuz.lol/id/.well-known/jwks.json >/dev/null
curl -fsS https://pdis.arbuz.lol/health >/dev/null
"${compose[@]}" exec -T prod-account-api python -m alembic current
```

Если текущая ревизия отличается, сначала сверить весь переход с владельцем VDS. Миграция `0012` сама добавляет две таблицы и индексы. Выгрузка и преобразование старых данных ей не требуются. После запуска проверить через тестовый аккаунт вход, прежний `/v1/entitlements`, текущий тариф и остаток квоты. Проверить прежний APK и новый APK в авиарежиме. Для выключенного контура авторизованный запрос создания с корректным телом должен ответить `503 yookassa_unavailable`, а платёжная запись не должна появиться. Вызов без авторизации должен вернуть 401. В логах проверять коды и внутренние идентификаторы трассировки без содержимого токенов.

## Откат

Сначала вернуть прежний образ без запуска мигратора из предыдущего выпуска. Добавленные таблицы совместимы с прежним account API. Сохранение таблиц оставляет историю тестовых операций для сверки.

```bash
PROD_ACCOUNT_IMAGE="$PREVIOUS_ACCOUNT_IMAGE" \
  "${compose[@]}" up -d --no-deps --no-build --force-recreate prod-account-api
curl -fsS http://127.0.0.1:18201/ready
curl -fsS https://pdis.arbuz.lol/id/.well-known/jwks.json >/dev/null
```

Если требуется вернуть именно схему 0011, сначала отдельно сохранить выгрузку новых таблиц и согласовать их удаление. Выполнить downgrade мигратором **нового** образа. Команда сервиса подменяется явно, чтобы не запускать штатный `upgrade head`. Затем при необходимости проверить права старым скриптом на ревизии 0011 и повторить проверки входа и лимитов. Полную копию БД восстанавливать только как отдельное решение о восстановлении данных, поскольку это может потерять записи, созданные после бэкапа.

```bash
PROD_ACCOUNT_IMAGE="pdis-account-api:prod-$APPROVED_SHA" \
  "${compose[@]}" run --rm --no-deps prod-account-migrate \
  python -m alembic downgrade 0011_community_roles_rewards
```

## Подключение реквизитов в следующем этапе

На выделенном тестовом окружении команда добавляет сетевой адаптер, отдельный идентификатор тестового магазина, серверный файл ключа, HTTPS-адрес возврата и адрес уведомлений. Порядок проверки: отмена, отложенное подтверждение, успешный платёж, повтор уведомления, частичный и полный возврат, потеря ответа на создание. На каждом шаге проверить `test=true`, привязку заказа и пересчёт доступа. Использовать только отдельную БД и отдельное окружение.

В рабочем режиме потребуются отдельный мерчант, ключ и настройка уведомлений. Их включение требует поддержки production в коде, проверки чеков и согласования условий подписки, повторной оплаты, возвратов и восстановления прежних покупок. Предложенные имена будущих серверных параметров — `YOOKASSA_SHOP_ID`, `YOOKASSA_SECRET_KEY_FILE` и `YOOKASSA_RETURN_URL`. В текущей ветке единственный читаемый переключатель — `YOOKASSA_MODE`. Подстановка реального ключа ничего не активирует. [Архитектура](YOOKASSA_MIGRATION.md) · [Тестирование ЮKassa](https://yookassa.ru/developers/payment-acceptance/testing-and-going-live/testing)
