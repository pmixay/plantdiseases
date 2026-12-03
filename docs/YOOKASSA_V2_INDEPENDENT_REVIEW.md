# Независимый аудит PlantDiseases — ЮKassa V2

**Результат на 3 декабря 2026 года.** Перенос подходит для обсуждения командой и для проверки с изолированным двойником провайдера. До подключения тестового магазина нужно устранить блокировку повторных покупок после сбоя и согласовать восстановление RuStore. До реальных платежей дополнительно нужны серверное подтверждение условий покупки, проверка сетевого адаптера и согласованный порядок сохранения платёжной истории. Критических дефектов P0 в проверенном контуре не выявлено.

Проверены `779ea2ce84152e005d87903156eddad719994ca6` (команда), `79dea6c624ce0697dba1c07e0ed068a87e187d20` (V2) и `ac9ab960ea312cb15212c24629085a5d88516d3e` (V1). Все три ветки существуют на GitHub и указывают на эти SHA. V2 содержит три коммита поверх базы. Прямой Git-доступ из локальной среды не прошёл, поэтому актуальность проверена через GitHub Compare, а исходники извлечены из локальных объектов по полным SHA. Diff содержит 50 путей с учётом переименования собранного JS. [База и V2](https://github.com/pmixay/plantdiseases/compare/779ea2c...79dea6c) · [V1](https://github.com/pmixay/plantdiseases/tree/ac9ab960ea312cb15212c24629085a5d88516d3e)

## Подтверждённые дефекты и условия проявления

| Приоритет и происхождение | Наблюдение и доказательство |
| --- | --- |
| **P1, AUD-002. Перенесено из V1. Блокер тестового магазина** | Если локальный заказ остался `pending` без идентификатора платежа, через 23 часа повторное создание возвращает `payment_reconciliation_required`. Запрос статуса без идентификатора возвращает тот же заказ. Любой новый запрос по этому аккаунту упирается в открытую запись, а другой тариф или период получает `payment_in_progress`. Каноническое уведомление может закрыть заказ, если платёж успел возникнуть и событие дошло. Для случая без уведомления кодового пути сверки или освобождения заказа нет. Интервал, выбор открытого заказа и отсутствие ветки отмены проверены по обеим версиям. Повторное создание без достоверной сверки ослабит защиту от двойного списания. [V2, строки 53–78 и 98–142](https://github.com/pmixay/plantdiseases/blob/79dea6c/account-server/app/services/yookassa_checkout.py#L53-L142) · [V1, строки 49–77](https://github.com/pmixay/plantdiseases/blob/ac9ab96/account-server/app/services/yookassa_checkout.py#L49-L77) |
| **P1 при выводе RuStore из checkout, AUD-001. Унаследованная связка** | При включённом жизненном цикле RuStore и выключенном Checkout уже связанная покупка может сохранять доступ. Для ранее не связанной покупки ответ `/entitlements` содержит пустой allowlist, а `verify_purchase` отказывает до обращения к провайдеру. В базе восстановление дополнительно скрыто флагом `PAYMENTS_OPEN=false`. V2 снимает клиентский барьер, но оставляет обе серверные зависимости. Поэтому обещать восстановление после отключения Checkout преждевременно. Локальный тест с раздельными флагами прошёл в Linux CI, на Windows проверку опередило правило прав файла RuStore. Вывод о ветке восстановления получен по серверу и Android. [Серверная проверка](https://github.com/pmixay/plantdiseases/blob/79dea6c/account-server/app/services/entitlements.py#L214-L225) · [Верификация](https://github.com/pmixay/plantdiseases/blob/79dea6c/account-server/app/services/entitlements.py#L299-L321) · [Ответ](https://github.com/pmixay/plantdiseases/blob/79dea6c/account-server/app/services/entitlements.py#L1755-L1772) · [Android](https://github.com/pmixay/plantdiseases/blob/79dea6c/android/app/src/main/java/com/plantdiseases/app/ui/pro/ProActivity.kt#L455-L471) |
| **P1 до реальных платежей, AUD-003. Перенесено из V1, распространено на Plus** | APK хранит цены на момент сборки. Сервер независимо загружает тот же файл при старте и фиксирует собственную цену для нового заказа. При обновлении цен старый APK продолжит показывать прежнюю сумму. Ответ checkout содержит ID, статус и URL. По нему Android не может сопоставить свою цену с суммой заказа и явно запросить новое согласие. Маркировка «Предварительная цена» уместна для закрытого предпросмотра. Что именно покажет платёжная страница при расхождении, в этой версии не проверяется. [Android-сборка](https://github.com/pmixay/plantdiseases/blob/79dea6c/android/app/build.gradle.kts#L58-L71) · [Каталог сервера](https://github.com/pmixay/plantdiseases/blob/79dea6c/account-server/app/billing/yookassa.py#L34-L53) · [DTO checkout](https://github.com/pmixay/plantdiseases/blob/79dea6c/account-server/app/services/yookassa_checkout.py#L262-L268) |
| **P2, V2. Действие «Управлять подпиской в RuStore» для другого источника** | Кнопка видна для платной ступени по плану и статусу, без проверки источника. Неверное действие уже было возможно для административной выдачи. V2 распространяет его на тестовые права ЮKassa. У пользователя с активным доступом ЮKassa кнопка по коду направляет в RuStore. Подтверждено чтением источников привязки, запуск кнопки с таким доступом не выполнялся. [Правило видимости](https://github.com/pmixay/plantdiseases/blob/79dea6c/android/app/src/main/java/com/plantdiseases/app/ui/pro/ProActivity.kt#L424-L444) · [Обработчик кнопки](https://github.com/pmixay/plantdiseases/blob/79dea6c/android/app/src/main/java/com/plantdiseases/app/ui/pro/ProActivity.kt#L101-L109) |
| **P2 до тестового магазина, V2. Восстановление заказа после полного закрытия Android** | CheckoutAttempt привязан к ID сессии и сохраняется в `savedInstanceState`. После обычного пересоздания состояние можно вернуть. После чистого запуска без восстановленного Bundle клиент не знает ID заказа. Новый запрос того же предложения может подхватить открытый заказ сервером. Кнопка обновления без ID обновляет доступ, но не возобновляет проверку заказа. Для другого предложения сохраняется серверный конфликт. Подтверждено статически, фактическое восстановление после закрытия процесса не прогонялось. [Сохранение](https://github.com/pmixay/plantdiseases/blob/79dea6c/android/app/src/main/java/com/plantdiseases/app/ui/pro/ProActivity.kt#L97-L125) · [Обновление](https://github.com/pmixay/plantdiseases/blob/79dea6c/android/app/src/main/java/com/plantdiseases/app/ui/pro/ProActivity.kt#L389-L411) |
| **P2, V2. Инструкция к выпуску не дожидается готовности** | После `up -d --force-recreate` инструкция выполняет один `curl` с `set -e`. Если контейнер ещё загружается, частично выполненный выпуск прервётся. Проверка `pg_restore -l` в блоке команд подтверждает читаемость списка, а полноценное восстановление резервной копии требуется отдельным шагом в тексте. [Шаги выпуска](https://github.com/pmixay/plantdiseases/blob/79dea6c/docs/YOOKASSA_DEPLOYMENT.md#L33-L55) |

### AUD-004. Откат PostgreSQL

**Откат образа со схемой 0016 подтверждён для выключенных платежей.** На PostgreSQL 18.7 запустил старый и новый account-сервер с ролью runtime. Оба вернули 200 на `/ready` и рассчитали Free для контрольного аккаунта. Записанные тестовые заказ и возврат сохранились, ревизия осталась 0016. Сценарий покрывает запуск кода account API, а не полный операторский запуск обоих Docker-образов. `/ready` проверяет доступность БД, поэтому сам по себе не удостоверяет схему. Старый Alembic не знает 0016 и должен быть исключён из отката образов.

**Риск P1 при downgrade с данными, перенесённый подход V1.** `0016 → 0015` удаляет обе новые таблицы. Прежние записи сохранились в живом тесте, история заказов и возвратов исчезает по определению миграции. Инструкция уже предлагает оставить 0016 при откате и отдельно сохранить новые таблицы перед откатом схемы. В ещё одной локальной БД применил V1 до `0012_yookassa_orders`. Мигратор V2 остановился с `Can't locate revision identified by '0012_yookassa_orders'`. Сценарий требует отдельного плана переноса, если прежняя база содержит операции. [Миграция](https://github.com/pmixay/plantdiseases/blob/79dea6c/account-server/migrations/versions/0016_yookassa_orders.py#L71-L73) · [Readiness](https://github.com/pmixay/plantdiseases/blob/79dea6c/account-server/app/main.py#L305-L328) · [Инструкция отката](https://github.com/pmixay/plantdiseases/blob/79dea6c/docs/YOOKASSA_DEPLOYMENT.md#L58-L76)

## Сохранение разработок команды

| Область | Что установлено |
| --- | --- |
| Free, Plus, Pro, лимиты V3 | В Android сохранены три карточки и карусель. Layout потерял два атрибута заглушки цены. Описания и сами значения политики `launch-2026-11-v3` не менялись. Новый источник участвует в уже существовавшем расчёте оплаченного доступа. |
| Права, выдачи и отзыв | Миграция 0016 добавляет собственные таблицы. Модель выдач и маршруты команды сохраняются. Изменение `PlanGrantService` передаёт источник выбранной подписки, сохраняя приоритет более высокой ступени. |
| Приоритет публикаций и календарь | Алгоритм ленты и ограничение полного лунного календаря со ступени Plus остались прежними. Тесты с двойником проверяют ступень, которую сервер отдаёт для приоритета, и квоты. Полный сценарий публикации из Android с тестовой покупкой не выполнялся. |
| Авторизация и регистрация | Старые серверные маршруты и конфигурация остались в diff без удаления. В Android сделан доступным внутренний вызов с проверкой ожидаемой сессии. Проверка действительного метода входа зависит от провайдера и среды. |
| Панель | Белый список прокси принимает `yookassa`, TypeScript-тип расширен, таблица показывает метку источника. Административные действия сохранены. Обе локальные сборки Vite выпустили соответствующие имена JS из репозитория. |

Проверены все группы изменённых файлов: workflow, API и OpenAPI, конфигурация и wiring, ORM и Alembic, расчёт доступа и checkout, Android Gradle, manifest, экран, DTO, ресурсы и тесты, инфраструктурные скрипты, панель с генерируемым бандлом и документация. `git diff --check` прошёл. На уровне diff нет признаков удаления других разработок команды. Регрессии и риски в платёжных действиях перечислены выше.

## Проверка платёжных инвариантов

- Доступ к созданию и статусу привязан к аккаунту из сессии. Типизированные тариф и период выбирают серверное предложение. Проверка ответа провайдера сопоставляет заказ, ID платежа, продавца, тестовый признак, сумму, валюту и состояние. Уведомление служит сигналом повторно прочитать состояние у провайдера. Эти ветви проверены штатным набором с изолированным двойником. [API](https://github.com/pmixay/plantdiseases/blob/79dea6c/account-server/app/api/routes.py#L836-L886) · [Проверки](https://github.com/pmixay/plantdiseases/blob/79dea6c/account-server/app/services/yookassa_checkout.py#L170-L258)
- PostgreSQL сериализует запись по строке аккаунта. Два потока с разными ID запроса получили один локальный заказ. Двойник получил два вызова создания и вернул один платёж. Два уведомления оставили один срок доступа. Это подтверждает локальный инвариант, а идемпотентность реального запроса остаётся свойством будущего адаптера и провайдера. [Тест конкурентности](https://github.com/pmixay/plantdiseases/blob/79dea6c/server/tests/account/test_yookassa_checkout.py#L471-L530)
- Повторная доставка, устаревшее состояние, частичный и полный возврат, отмена, истечение, календарные сроки, четыре предложения, повышение Plus → Pro и независимость выдач покрыты тестами. Полный возврат убирает доступ от своего заказа, частичный сохраняет его. При конкуренции источников сервер выбирает старший действующий тариф. Условия повышения с денежным зачётом отсутствуют. Прежняя активная покупка RuStore блокирует checkout ЮKassa, включая переход на старший тариф. [Сценарии тестов](https://github.com/pmixay/plantdiseases/blob/79dea6c/server/tests/account/test_yookassa_checkout.py#L145-L395) · [Выбор доступа](https://github.com/pmixay/plantdiseases/blob/79dea6c/account-server/app/services/entitlements.py#L1708-L1754)
- Синтетические заказы доступны только при сочетании `ENVIRONMENT=test`, `YOOKASSA_MODE=sandbox`, выключенного RuStore Checkout и внедрённого провайдера. Реальный сетевой адаптер отсутствует. Compose задаёт `off`, Android держит `PAYMENTS_OPEN=false`, схема допускает только тестовые заказы. В production-тесте двойник не получает обращений. Отдельно на живой PostgreSQL подтверждены права runtime на DML новых таблиц, отсутствие CREATE, TRUNCATE и права менять номер миграции, а также чтение без записи у backup. [Условия подключения](https://github.com/pmixay/plantdiseases/blob/79dea6c/account-server/app/main.py#L53-L76) · [Ограничения PostgreSQL](https://github.com/pmixay/plantdiseases/blob/79dea6c/account-server/migrations/versions/0016_yookassa_orders.py#L30-L50)

Проверенные сочетания включают Free, RuStore Plus и Pro, все четыре предложения ЮKassa, административные Plus и Pro, отмену и возврат при независимом доступе и возврат к Plus после прекращения Pro. Три одновременно действующих источника в сквозном сценарии Android → API → панель, повреждение процесса между оплатой и выдачей, повторный вход после реального платежа и работа старого APK с обновлённой ценой без адаптера не проверены. Статический анализ подтверждает барьеры сессии, а не результат этих прогонов.

## Перепроверка тестов

| Проверка | `779ea2c` | `79dea6c` |
| --- | --- | --- |
| Linux CI, полный pytest | 1 878 прошли | 1 895 прошли, 1 пропуск |
| Windows, `pytest tests/account`, Python 3.14.0 | 361 прошёл, 20 падений | 378 прошли, 20 падений, 1 пропуск |
| Windows, Ruff | Прошёл | Прошёл |
| mypy | CI прошёл. Локально ошибка импорта MaxMind и затем `open_database` при явном пути к установленному модулю | Те же результаты |
| TypeScript и Vite | CI и локальная проверка прошли | CI и локальная проверка прошли |
| Android CI | Прошло задание сборки, тестов и подписи; сохранён release APK точного SHA | Прошли ktlint, detekt, Release Unit Tests, Debug DefaultBuildIdentityTest, RecoveryProduction RecoveryBuildIdentityTest, assembleDebug. APK этого задания не опубликован |
| PostgreSQL 18.7 | Применение схемы до 0015, проверка запуска старого сервера на 0016 | 18 платёжных тестов, включая живую PostgreSQL; отдельно проверены роли, старый сервер на 0016 и развилка V1 |

Точное приращение сервера — **18 тестовых случаев из 10 функций**, включая параметризации и живую PostgreSQL. Поэтому CI добавляет 17 выполненных и один пропущенный. В Android добавлены три тестовых метода и удалён класс прежних проверок видимости по каталогу RuStore. Новые тесты фиксируют четыре цены, видимость переходов по ступени и валидацию URL/ID. Проверки суммы, принадлежности заказа, однократного начисления и старшинства плана имеют самостоятельные утверждения о результате. Контролируемая мутация не выполнялась, устойчивость тестов к четырём предложенным мутациям не подтверждена. [Серверные тесты](https://github.com/pmixay/plantdiseases/blob/79dea6c/server/tests/account/test_yookassa_checkout.py) · [Тесты Android](https://github.com/pmixay/plantdiseases/blob/79dea6c/android/app/src/test/java/com/plantdiseases/app/ui/pro/CheckoutPreviewTest.kt)

Цифры и задачи взяты из журналов GitHub Actions соответствующих заданий. Полный Linux-прогон и локальный прогон account имеют разный охват. Локальные итоги Windows ниже относятся только к account-серверу. Начатые полные Windows-прогоны не дали итоговых JUnit-отчётов. [CI базы](https://github.com/pmixay/plantdiseases/actions/runs/46507745925) · [Сервер V2](https://github.com/pmixay/plantdiseases/actions/runs/47039257884/job/144023261015) · [Android V2](https://github.com/pmixay/plantdiseases/actions/runs/47039257884/job/144023260961)

### Все 20 расхождений Windows

Сопоставлены идентификаторы и трассировки JUnit двух запусков в одной среде. После исключения временных путей и адресов объектов каждый случай имеет одинаковую первичную причину.

| Тест | Причина в обеих версиях |
| --- | --- |
| `test_production_requires_community_deletion_url` | Проверку URL опережают слишком широкие права signing key. |
| `test_production_accepts_fixed_path_on_explicit_private_http_service` | Отказ по правам signing key. |
| `test_production_rejects_unencrypted_remote_postgres` | Проверку TLS опережает отказ по правам signing key. |
| `test_database_local_flag_only_accepts_internal_service_hostnames` | Проверку имени хоста опережает отказ по правам signing key. |
| `test_email_password_auth_needs_the_switch_and_a_mailer` | Проверку настроек входа опережает отказ по правам signing key. |
| `test_production_requires_all_secret_files` | Отказ по правам encryption key возникает до ожидаемой ошибки signing key. |
| `test_internal_service_token_may_be_group_readable_but_not_group_writable` | Проверку токена опережает отказ по правам signing key. |
| `test_safe_production_settings_are_accepted` | Отказ по правам signing key. |
| `test_rustore_billing_is_off_by_default_and_requires_complete_secret_config` | Отказ по правам файла ключа RuStore. |
| `test_rustore_checkout_can_stop_while_lifecycle_configuration_remains_active` | Отказ по правам файла ключа RuStore. |
| `test_complete_mail_settings_build_an_smtp_mailer` | POSIX-проверка прав пароля возвращает `None` вместо mailer. |
| `test_service_starts_and_gates_email_on_mail_settings[True]` | По той же причине `mail_available=False`. |
| `test_the_smtp_port_setting_chooses_the_tls_mode[465-steps0]` | SMTP-объект не создан из-за прав пароля. Вызов `send` падает. |
| `test_the_smtp_port_setting_chooses_the_tls_mode[587-steps1]` | Та же причина для конфигурации STARTTLS. |
| `test_generator_creates_private_valid_keys_and_never_overwrites` | Проверка свежего `signing.json` считает права небезопасными. |
| `test_generator_can_isolate_group_readable_internal_token` | Проверку токена опережает отказ по правам свежего signing key. |
| `test_generator_rejects_relaxed_existing_key_permissions` | Отказ по правам свежего signing key до сценария изменения прав. |
| `test_generator_refuses_symlinked_key_files` | Создание симлинка возвращает WinError 1314. |
| `test_readiness_reports_mail_configuration_without_connecting[overrides0-configured]` | SMTP не создаётся, состояние `unavailable` вместо `configured`. |
| `test_malformed_encryption_key_file_fails_closed` | Отказ по правам encryption key наступает до чтения некорректного содержимого. |

Реализация системных проверок — [файлы секретов](https://github.com/pmixay/plantdiseases/blob/79dea6c/account-server/app/config.py#L626-L641), [SMTP-пароль](https://github.com/pmixay/plantdiseases/blob/79dea6c/account-server/app/mail.py#L126-L137), [генерация ключей](https://github.com/pmixay/plantdiseases/blob/79dea6c/account-server/app/generate_test_keys.py#L32-L42).

## Развёртывание и происхождение изменений

Для полного выпуска предусмотрен `prod-account-migrate` из нового account-образа. Он применяет Alembic и после миграции приводит роли в соответствие со схемой. Затем обновляется `prod-account-api`, а `prod-app-api` нужен для новой метки источника и совместимого прокси панели. Существующий nginx передаёт `/id/` в account API на 18201. Compose продолжает использовать существующий PostgreSQL. Перезапуск nginx или замена PostgreSQL из diff не следуют. Android выпускается отдельно. Пути к Compose, env и build override сверены по репозиторию. Фактические файлы, образы и состояние VDS не проверялись. [Compose](https://github.com/pmixay/plantdiseases/blob/79dea6c/deploy/production-vds/compose.production.yml#L110-L220) · [nginx](https://github.com/pmixay/plantdiseases/blob/79dea6c/deploy/production-vds/nginx/pd-account-prod.conf#L21-L46) · [Роль app API](https://github.com/pmixay/plantdiseases/blob/79dea6c/deploy/production-vds/compose.production.yml#L244-L269)

Из V1 перенесены общий каталог, контракт адаптера, проверка платежа и отдельный журнал заказов и возвратов. Однотарифный интерфейс V1 не перенесён. V2 использует карусель команды и добавляет Plus к каталогу и расчёту доступа. Новый провайдер использует существующий SQLAlchemy и Ktor. Существенного расширения зависимостей diff не показывает. Перенумерация миграции нужна из-за занятой в ветке команды позиции 0012.

В порядке работ:

1. До реального изменения RuStore развести серверное разрешение новых покупок, восстановление существующих и фоновую сверку. Проверить незарегистрированную старую подписку при выключенном Checkout.
2. До тестового магазина ввести сверку открытого заказа и безопасное восстановление после закрытия Android. Добавить явные тесты границы 23 часов и сбоя между созданием у провайдера и локальной записью. Привязать действие управления к источнику доступа.
3. Подключить сетевой адаптер к отдельному магазину. Проверить его контракт по актуальной спецификации, короткие сбои, возвраты, повторную доставку, повторный вход и полный путь от приложения до доступа и панели.
4. До реальных платежей зафиксировать подтверждаемое клиентом предложение, порядок продления и повышения тарифа, чеки, возвраты, срок хранения и откат с сохранением журнала. Проверить восстановление резервной копии и дополнить операторские проверки готовности.

## Восемь заключений

1. **Исходная задача переноса.** В заявленном объёме экспериментального контура выполнена. Сетевой адаптер сознательно отложен. Само исходное ТЗ реализации, кроме описания в репозитории и предоставленного ТЗ аудита, отдельно не представлено.
2. **Разработки коллег.** Сохранены в проверенном diff и при сравнительных проверках. В V2 изменено отображение цен и маршрутизация будущей оплаты.
3. **Регрессии.** Для обычной эксплуатации с закрытой оплатой блокирующей новой регрессии не установлено. Для будущего доступа ЮKassa V2 расширяет ошибочное действие управления. Основные платёжные блокеры связаны с условиями открытия checkout.
4. **Тестовый контур.** Прошёл проверки с изолированным двойником и живой PostgreSQL. Безопасность сетевого платежа и реальные условия магазина остаются предметом отдельного допуска.
5. **Предыдущий отчёт.** Числа CI и account-тестов, совпадение каждого из 20 падений и результаты PostgreSQL подтверждены. Сохранность всех иных веток за время чужой работы нельзя доказать текущим снимком. Сверены три названные ветки и локальный diff.
6. **Показ команде.** Да, как предварительный экран тарифов и серверный прототип с зафиксированными ограничениями.
7. **Развёртывание с выключенной оплатой.** Допустимо после сверки ревизии, резервной копии с пробным восстановлением и проверки текущих прав RuStore. Готовность конкретного VDS не установлена.
8. **Первое исправление.** Закрыть блокировку открытого заказа, определить политику восстановления RuStore и проверить её до смены настроек. Перед подключением магазина согласовать протокол подтверждения цены.

## Визуальное сравнение Android

Эмулятор Android 15 (API 35), 1080 × 2400, 480 dpi, русский язык приложения, гость, авиарежим. Съёмка командой `adb exec-out screencap -p`. Каждый кадр проверен по выбранному периоду и центральной карточке в дереве UI. Free показан при обоих положениях переключателя, который относится к платным предложениям.

### Исходная версия — `claude/likikikpa`

Установлен подписанный release APK коммита `779ea2c` из GitHub Actions. SHA‑256 совпал с артефактом `07fed913df64268f94eefb66ee0dc0fb421b30ae088881f8f57626f909f55073`, подпись APK v2 прошла проверку. В авиарежиме Plus и Pro показывают «Цена скоро появится» и «Продолжить в RuStore» для обоих периодов. [Артефакт CI](https://github.com/pmixay/plantdiseases/actions/runs/46507745925/artifacts/15422985413)

### V2 после исправлений — `feature/yookassa-payment-v2`

При первоначальном аудите CI коммита `79dea6c` собрал Debug APK без публикации артефакта, а локальные сборки остановились на загрузке библиотек VK ID. В сравнении ниже использован опубликованный Debug APK коммита исправлений `7b9c7de`. CI подтвердил подпись одноразовым ключом раннера. SHA-256 скачанного файла совпал с журналом CI и метаданными артефакта. [Первоначальный CI V2](https://github.com/pmixay/plantdiseases/actions/runs/47039257884) · [Debug APK](https://github.com/pmixay/plantdiseases/actions/runs/47178600960/artifacts/15761409371)

На снимках V2 Plus стоит 199 ₽ за месяц или 1 290 ₽ за год, Pro — 399 ₽ или 2 490 ₽. В обоих периодах экран сообщает о предварительной цене. Кнопки платных планов показывают «Перейти к оплате». Структура карусели и тексты преимуществ сохранены. У Free оба положения переключателя показывают один и тот же бесплатный тариф.

| Режим | До · `779ea2c` | После · `7b9c7de` |
| --- | --- | --- |
| Светлая · Месяц · Free | ![Светлая, Месяц, Free](yookassa-v2-review-screenshots/before-light-monthly-free.png) | ![Светлая, Месяц, Free](yookassa-v2-review-screenshots/after-light-monthly-free.png) |
| Светлая · Месяц · Plus | ![Светлая, Месяц, Plus](yookassa-v2-review-screenshots/before-light-monthly-plus.png) | ![Светлая, Месяц, Plus](yookassa-v2-review-screenshots/after-light-monthly-plus.png) |
| Светлая · Месяц · Pro | ![Светлая, Месяц, Pro](yookassa-v2-review-screenshots/before-light-monthly-pro.png) | ![Светлая, Месяц, Pro](yookassa-v2-review-screenshots/after-light-monthly-pro.png) |
| Светлая · Год · Free | ![Светлая, Год, Free](yookassa-v2-review-screenshots/before-light-yearly-free.png) | ![Светлая, Год, Free](yookassa-v2-review-screenshots/after-light-yearly-free.png) |
| Светлая · Год · Plus | ![Светлая, Год, Plus](yookassa-v2-review-screenshots/before-light-yearly-plus.png) | ![Светлая, Год, Plus](yookassa-v2-review-screenshots/after-light-yearly-plus.png) |
| Светлая · Год · Pro | ![Светлая, Год, Pro](yookassa-v2-review-screenshots/before-light-yearly-pro.png) | ![Светлая, Год, Pro](yookassa-v2-review-screenshots/after-light-yearly-pro.png) |
| Тёмная · Месяц · Free | ![Тёмная, Месяц, Free](yookassa-v2-review-screenshots/before-dark-monthly-free.png) | ![Тёмная, Месяц, Free](yookassa-v2-review-screenshots/after-dark-monthly-free.png) |
| Тёмная · Месяц · Plus | ![Тёмная, Месяц, Plus](yookassa-v2-review-screenshots/before-dark-monthly-plus.png) | ![Тёмная, Месяц, Plus](yookassa-v2-review-screenshots/after-dark-monthly-plus.png) |
| Тёмная · Месяц · Pro | ![Тёмная, Месяц, Pro](yookassa-v2-review-screenshots/before-dark-monthly-pro.png) | ![Тёмная, Месяц, Pro](yookassa-v2-review-screenshots/after-dark-monthly-pro.png) |
| Тёмная · Год · Free | ![Тёмная, Год, Free](yookassa-v2-review-screenshots/before-dark-yearly-free.png) | ![Тёмная, Год, Free](yookassa-v2-review-screenshots/after-dark-yearly-free.png) |
| Тёмная · Год · Plus | ![Тёмная, Год, Plus](yookassa-v2-review-screenshots/before-dark-yearly-plus.png) | ![Тёмная, Год, Plus](yookassa-v2-review-screenshots/after-dark-yearly-plus.png) |
| Тёмная · Год · Pro | ![Тёмная, Год, Pro](yookassa-v2-review-screenshots/before-dark-yearly-pro.png) | ![Тёмная, Год, Pro](yookassa-v2-review-screenshots/after-dark-yearly-pro.png) |

**P3, унаследовано.** В тёмной теме исходного APK чёрная стрелка «Назад» сливается с фоном. В исправленном V2 она использует цвет текущей темы. [Разметка исходного V2](https://github.com/pmixay/plantdiseases/blob/79dea6c/android/app/src/main/res/layout/activity_pro.xml#L10-L15) · [Разметка после исправлений](https://github.com/pmixay/plantdiseases/blob/7b9c7de/android/app/src/main/res/layout/activity_pro.xml#L10-L16)

[Отчёт об исправлениях](YOOKASSA_V2_FIXES.md)
