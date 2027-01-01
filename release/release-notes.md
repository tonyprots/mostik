Mostik {{VERSION}} for macOS 14.2 and later, Apple silicon. По-русски — ниже.

## What’s new

{{WHATS_NEW_EN}}

## Install with one command

```bash
curl -fsSL https://tonyprots.github.io/mostik/install.sh | bash
```

The command downloads the `.dmg` below, checks that the app is signed with the “Mostik Release” certificate, puts it in Applications and opens it. There will be no “could not verify the developer” window. You can also ask an agent: “Install Mostik: curl -fsSL https://tonyprots.github.io/mostik/install.sh | bash”.

## Install from the .dmg

Mostik is signed with the project’s own certificate, not an Apple Developer one, so macOS stops the first launch from a `.dmg` downloaded in a browser. You need to do this once:

1. Open the `.dmg` and drag Mostik to Applications.
2. Launch Mostik. macOS will say it cannot verify the developer. Click Done.
3. Open System Settings → Privacy & Security, scroll to Security and click “Open Anyway” next to Mostik. Confirm with your password or Touch ID.
4. Mostik opens and asks for permissions: Microphone, Accessibility (inserting text) and, for meetings, System Audio Recording and Screen Recording.

On macOS 15 Sequoia and later, Control-click no longer works for this; System Settings is the only way.

## Updates

Mostik checks for a new version once an hour, downloads it in the background and installs it when you are away from the Mac and nothing is being recorded, or right away when you click Update. Mostik downloads the update itself, so the macOS warning from step 2 does not come back, and your permissions stay: all versions are signed with the same certificate.

---

# По-русски

Mostik {{VERSION}} для macOS 14.2 и новее, Apple silicon.

## Что нового

{{WHATS_NEW_RU}}

## Установка одной командой

```bash
curl -fsSL https://tonyprots.github.io/mostik/install.sh | bash
```

Команда скачивает `.dmg` ниже, проверяет, что приложение подписано сертификатом «Mostik Release», ставит его в «Программы» и открывает. Окна «не удалось проверить разработчика» не будет. Можно попросить и агента: «Install Mostik: curl -fsSL https://tonyprots.github.io/mostik/install.sh | bash».

## Установка из .dmg

Mostik подписан собственным сертификатом проекта, а не сертификатом Apple Developer, поэтому при первом запуске из скачанного браузером `.dmg` macOS его остановит. Так нужно сделать один раз:

1. Откройте `.dmg` и перетащите Mostik в «Программы».
2. Запустите Mostik. macOS скажет, что не может проверить разработчика, — нажмите «Готово».
3. Откройте «Системные настройки → Конфиденциальность и безопасность», прокрутите до раздела «Безопасность» и нажмите «Всё равно открыть» рядом с Mostik. Подтвердите паролем или Touch ID.
4. Mostik откроется и попросит разрешения: микрофон, Универсальный доступ (вставка текста), для встреч — звук системы и «Запись экрана».

На macOS 15 Sequoia и новее открыть через Control-клик больше нельзя — только так, через Системные настройки.

## Обновления

Mostik раз в час проверяет, не вышла ли новая версия, скачивает её в фоне и ставит, когда вы отошли от Mac и ничего не записывается, или сразу по кнопке «Обновить». Обновление скачивает сам Mostik, поэтому предупреждения macOS из шага 2 больше не будет, а разрешения сохранятся: все версии подписаны одним сертификатом.
