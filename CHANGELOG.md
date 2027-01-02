# Журнал изменений / Changelog

Формат — [Keep a Changelog](https://keepachangelog.com/ru/1.1.0/), версии — [SemVer](https://semver.org/lang/ru/).
English text follows each release.

## 0.1.23 — 2027-01-02

### Встречи
- Мостик узнаёт имя собеседника по самому разговору. Если к нему обращаются («Ксюш, а по срокам что?», «Спасибо, Тимур») или он представляется сам, реплики подписываются именем. Лучше всего это работает на разговоре вдвоём и когда встреча есть в календаре. Если опоры мало, имя остаётся подсказкой «возможно». Всё считается на этом Mac, без модели и без интернета.
- Один собеседник теперь гораздо реже распадается на нескольких. Раньше полная тишина между репликами сбивала разделение по голосам, и на разговоре вдвоём появлялись лишние «Собеседник 2» и «Собеседник 3». Уже расшифрованные встречи не меняются.
- Имена собеседников чаще берутся прямо с окна звонка. Мостику хватает дважды увидеть, что плитка с именем подсвечена, пока звучит голос. Раньше окно должно было быть на виду больше половины речи человека.
- Имена читаются и тогда, когда окно Телемоста или Zoom на другом рабочем столе. Телемост в браузере — тоже, пока его вкладка открыта. Нужен доступ «Запись экрана»; картинка для этого не сохраняется и никуда не уходит.
- Гость, который подписан одним словом («Мария»), тоже узнаётся. Зелёный фон плитки без видео больше не принимается за рамку говорящего.
- Teams: Мостик узнаёт, кто говорит, по окну звонка. Включать субтитры для этого больше не обязательно. Способ взят из открытых разборов Teams, на своих звонках ещё не проверен; если имена не появились, включите субтитры, как раньше.
- Если источники называют разных людей, Мостик верит окну звонка, когда видел там, кто говорит. Если видел только список участников, а в календаре другой человек, остаётся «Собеседник 1», и оба имени показаны как возможные. Раньше побеждало имя из календаря. Имя, которое вы убрали, само больше не вернётся.
- Мостик лучше узнаёт знакомых по голосу: с другим микрофоном, в шуме и после одного короткого разговора. Имя по-прежнему только предлагается. Новая модель, 19 МБ, скачается сама, если «Узнавать собеседников по голосу» включено. Людей, которых Мостик уже помнит, он узнаёт и дальше.
- Голос проверяет имена из календаря и окна звонка. Если имя знакомое, а голос точно другой, останется «Собеседник 1».
- У имени, которое Мостик поставил сам, появилась кнопка «Запомнить голос». Нажмите, и на следующих встречах он узнает этого человека по голосу. Сам Мостик голоса по-прежнему не запоминает.
- Имя из календаря на встрече один на один ставится осторожнее. Если в это время шли две встречи, запись началась не вместе с событием или людей в звонке больше, чем приглашено, Мостик только предлагает имя: «Возможно: …».
- Бот-протоколист среди приглашённых больше не мешает узнать собеседника, а почта вида petr.ivanov@… показывается именем.
- Когда называете говорящего, под полем есть приглашённые из календаря: имя ставится одним нажатием. Если выбрать для встречи другое событие, имя единственного собеседника обновится.
- Встречи подряд: если зайти на следующую за пару минут до начала, Мостик возьмёт её событие, а не то, что заканчивается. Из Календаря macOS больше не берутся отменённые встречи, те, от которых вы отказались, и отказавшиеся участники.

### Диктовка
- После отпускания клавиши в плашке одна надпись «Расшифровка» и одна полоса до готового текста. Раньше надпись менялась на «Сверяю» и «Причёсываю», и полоса от этого прыгала.
- Из плашки убран выбор языка. Он остался в Настройках → Основное.
- Посреди фразы больше не появляются внезапные точки, вопросительные знаки и заглавные буквы. Раньше каждая пауза раздумья выглядела для Мостика концом предложения. Теперь новый кусок речи он слушает вместе с концом предыдущего и по смыслу решает, кончилась ли фраза. Работает на всех языках, причёсывание для этого не нужно. Слова рядом с паузами тоже распознаются точнее.
- Советов у слов под вопросом стало гораздо меньше, и ошибаются они реже. Mostik советует только английское слово или название, которое знает, и только когда услышанное не похоже на обычное слово. Другие формы русских слов, чужие имена и куски фраз больше не предлагаются. Советы у прежних диктовок остаются как были.

### Исправлено
- Список, открытый мышью, больше не обводит рамкой первый пункт. Управление с клавиатуры осталось: рамка появляется по первой клавише, а если список открыт с клавиатуры — сразу.

English:
- Mostik recognises people by the conversation itself. When someone is addressed by name (“Michelle, what do you think?”, “Thanks, Tim”) or introduces themselves, their lines get that name. It works best one-on-one and when the meeting is in your calendar. With little to go on, the name stays a “possible” hint. Everything runs on this Mac, with no model and no internet.
- One person on a call is now far less often split into several. Complete silence between phrases used to confuse speaker separation, so a one-on-one could end up with an extra “Speaker 2” and “Speaker 3”. Meetings that are already transcribed stay as they are.
- Names are now picked up from the call window far more often. Mostik only needs to see a named tile highlighted twice while that voice is talking. Before, the window had to be visible for more than half of the person’s speech.
- Names are also read when the Telemost or Zoom window is on another desktop, and for Telemost in a browser while its tab is open. This needs Screen Recording access; the picture is not saved and never leaves your Mac.
- A guest shown with a single word (“Maria”) is recognised too, and a green tile without video is no longer mistaken for the speaker’s frame.
- Teams: Mostik can now tell who is speaking from the call window, so captions are no longer required. The method comes from published teardowns of Teams and hasn’t been tried on our own calls yet; if names don’t appear, turn captions on as before.
- When sources disagree, Mostik trusts the call window if it saw who was speaking there. If it only saw the list of participants and the calendar names someone else, the line stays “Speaker 1” and both names are listed as possible. The calendar name used to win. A name you removed no longer comes back by itself.
- Mostik recognises familiar voices better: with a different microphone, in noise and after a single short conversation. It still only suggests the name. The new 19 MB model downloads by itself if “Recognise people by voice” is on. People Mostik already remembers are still recognised.
- The voice now checks names taken from the calendar and the call window. If the name is familiar but the voice is clearly someone else’s, the line stays “Speaker 1”.
- Names that Mostik filled in by itself now have a “Remember voice” button. Click it, and at later meetings Mostik will recognise that person by voice. It still never remembers voices on its own.
- On one-on-one calls the calendar name is applied more carefully. If two meetings overlapped, the recording didn’t start together with the event, or more people joined than were invited, Mostik only suggests the name: “Maybe: …”.
- A note-taking bot among the invitees no longer prevents Mostik from naming the other person, and an email like petr.ivanov@… is shown as a name.
- When you name a speaker, the calendar invitees are listed under the field, one click each. If you pick another event for a meeting, the only other speaker’s name is updated.
- Back-to-back meetings: if you join the next one a couple of minutes early, Mostik picks its event, not the one that is ending. From the macOS calendar, Mostik no longer takes cancelled meetings, meetings you declined, or invitees who declined.
- After you release the key, the pill shows one label, “Transcribing”, and one progress bar until the text is ready. The label used to change to “Checking” and “Polishing”, which made the bar jump.
- The language menu is gone from the pill. Choose the language in Settings → General.
- Stray periods, question marks and capital letters no longer show up in the middle of a sentence. Mostik used to treat every thinking pause as the end of a sentence. Now it listens to each new stretch of speech together with the end of the previous one and decides by meaning. It works in every language and does not need text polishing. Words next to pauses are recognized more accurately too.
- Far fewer suggestions next to unsure words, and fewer wrong ones. Mostik now suggests only an English word or name it knows, and only when what it heard isn’t an ordinary word. Other forms of Russian words, guessed names and fragments of phrases are no longer suggested. Suggestions on earlier dictations stay as they were.
- A list opened with the mouse no longer shows a focus ring on its first item. Keyboard control still works: the ring appears on the first key press, or right away if you opened the list from the keyboard.

## 0.1.22 — 2027-01-02

### Встречи
- Страница встречи собрана заново. В «Итоге» сразу идут сводка, слайды и ваши заметки, потом задачи, решения и темы. Отдельной вкладки «Задачи» больше нет.
- Если сводки нет, вверху одна плашка с причиной и кнопкой, а расшифровка открыта сразу под ней.
- Письмо, задачи и событие собраны в меню «Отправить». Файл расшифровки, ссылка на него и картинки для сводки — в меню «…». Предложения в словарь остались в левой колонке.
- Заметки пишутся во время записи. У прошедшей встречи поля для них больше нет, а сделанные заметки стоят сразу под сводкой и слайдами.
- Слайды звонка теперь есть на странице встречи. Лента стоит в «Итоге» и «Расшифровке», кадры идут по времени записи. Щелчок увеличивает слайд, стрелки листают. Кнопки под ним включают запись с этой секунды или ведут к реплике в расшифровке. Во время прослушивания в ленте выделен слайд, который тогда был на экране.
- Слайды снимаются чаще: Мостик смотрит на звонок раз в 3 секунды, а не в 10, и замечает новый слайд, даже если сменился только текст. Слайды идут и тогда, когда вы ушли со звонка на другой рабочий стол.
- В слайды больше не попадают другие приложения. Раньше, пока Телемост был на другом рабочем столе, Мостик мог снять открытый мессенджер. Теперь снимается только окно звонка: в браузере — пока открыта вкладка звонка, в мессенджере — только когда звонок идёт в нём самом. Если в окне мессенджера видна переписка, нужно ваше согласие: включите слайды сами или нажмите «Снимать и здесь» во время звонка. Не нашлось окна звонка — кадра нет.
- Если слайды не снимаются, Мостик говорит почему: строкой во время записи и на странице встречи.
- Лишний слайд можно убрать в Корзину: откройте его и нажмите ⌫ или значок корзины. Его текст тоже уйдёт из поиска. Если он успел попасть в сводку, пересоберите её.
- В сводку идут слайды со всей встречи, а не первые двенадцать.
- Сводку по умолчанию делает модель на этом Mac, если она скачана, а другую вы не выбирали. Расшифровка никуда не уходит. Выключенную модель Мостик сам не включит, на Mac с 8 ГБ памяти — тоже.
- Если сводки нет, у встречи написано почему, и рядом кнопка: «Сделать на этом Mac» или «Скачать модель». Когда модель скачается, сводка этой встречи начнётся сама.
- Из встречи кнопка выбора модели ведёт в «Настройки → Встречи», сразу к строке «Модель для встреч», а не в «Текст». Если модель на этом Mac не скачана, её можно скачать там же.
- Ради одних только встреч модель больше не загружается в память заранее.
- В Finder встречи видны под понятными именами: «2026-12-29 — Синк по бюджету» вместо «2026-12-29-171200». «Показать в Finder» открывает новую папку `meetings-by-title` и выделяет в ней нужную встречу. Переименовали встречу — имя обновится само. Сами папки встреч остались на месте, поэтому поиск, агенты и ваши скрипты работают как раньше.
- Вкладка «Встречи» стала спокойнее. Вверху одна кнопка «Записать встречу», а «Офлайн-встреча», когда Mac работает как диктофон, и «Расшифровать запись» — в списке у её стрелки. Термины следующей встречи убраны: слова из словаря и так учитываются. Встречи разложены по дням. Ближайшая встреча занимает две строки, повестка и заметка к ней открываются щелчком. Сорвавшуюся расшифровку можно повторить прямо из списка.
- У идущей записи своя страница: крупное время, «Пауза» и «Завершить», под ними поле заметки: в одну строку, а с текстом растёт. Enter сохраняет заметку к той секунде, когда вы начали её писать. Тут же видно, что будет со звуком и слайдами, а сразу под заметкой идёт расшифровка по ходу. На Mac с 8 ГБ памяти она по-прежнему выключена, включить её можно здесь же: черновик пойдёт с этого места.
- Вопросы по встречам живут в одном месте: поле «Спросить или найти…» над списком. Кнопка справа от вкладок убрана, ⌘K работает с любой вкладки.

### Настройки
- Новый раздел «Распознавание»: точность, настройки для разработчиков и диагностика. Раньше это было свёрнуто в «Приватность и данные → Дополнительно».
- У «Второго распознавания терминов» и «IT-терминов» видно, сколько весит модель. Включили настройку, и модель скачается сама. Списка установленных моделей больше нет: модели показываются, только когда чего-то не хватает.
- Диагностика сжимается до строки «Всё хорошо», а если что-то не так, показывает только проблемы. Полный список открывает «Подробнее».
- «Учиться на правках» работает всегда, переключателя нет, даже если раньше он был выключен. Слово попадает в словарь только после «Запомнить», поля паролей не читаются.
- «Держать микрофон наготове» убрано: микрофон открывается, только когда вы начинаете диктовку.
- «Вставлять по ходу причёсывания» видно, только когда текст правит модель на этом Mac.
- В «Приватности и данных» у каждой строки «Что уходит с этого Mac» теперь свой переключатель: отправку можно включить и выключить сразу, не переходя в другой раздел. Облако по-прежнему включается только после предупреждения и вашего согласия.
- «Встречи» идут по порядку: перед встречей, во время, после. У пунктов понятные пояснения, источники календаря стоят подпунктами, а свои скрипты переехали в «Для разработчиков».
- Вышли со звонка, и запись остановится сама. Если по календарю прошло 90 % встречи, сразу. Если меньше или встречи в календаре нет, через минуту, и это можно отменить. Вернулись на звонок, и запись идёт дальше. Переключателя нет. Раньше запись останавливалась и по времени в календаре, даже если разговор продолжался.
- Слайды звонка снимаются по умолчанию, если у Mostik есть доступ «Запись экрана». У тех, кто уже пользуется Mostik, остаётся прежний выбор.
- «Узнавать собеседников по голосу» само скачивает модель голоса. Вместо трёх режимов шума и эха один переключатель «Убирать эхо, если звонок звучит вслух».
- В «Основном», «Тексте» и «Агентах» больше нет свёрнутых блоков и серых переключателей: видно только то, что сейчас работает. Подпункты стоят с отступом под своей настройкой. Всё для разработчиков собрано внизу «Агентов».
- Выбрали модель «На этом Mac», и она скачается сама. Размер и «Остановить» видны под выбором.
- Списки в настройках («Добавить сценарий», «Добавить приложение», срок хранения, микрофон, голос) открываются в собственном окошке, а не в системном меню, которое на macOS 27.3 не открывалось.
- Остальные настройки на месте и значений не поменяли.

### Словарь и диктовки
- «Словарь» открывается на «Моих словах». Добавить слово можно в одной строке: как пишется и, если нужно, как слышится. Ниже — правки, которые вы сделали дважды, и ваши слова таблицей. Перенос из Handy, Wispr Flow, CSV-файла и буфера собран в кнопку «Загрузить список слов…».
- Слева — сколько слов Mostik узнаёт в речи и каких они видов, ниже «Мои слова», «Все слова» и «Где ещё искать слова»: проект, папки и календарь. Значок слова того же цвета, что его вид.
- В списке диктовок видно, какой текст не дошёл до поля: у него пометка «не вставлено».

### Исправлено
- Кнопка «…» у диктовок, встреч, говорящих и задач открывает собственный список Мостика вместо системного меню: на macOS 27.3 системное меню не открывалось. Нажимать можно на всю кнопку, а подробности диктовки видны сразу.

English:
- The meeting page is rebuilt. Summary opens with the overview, the slides and your notes, followed by tasks, decisions and topics. There is no separate Tasks tab any more.
- When there is no summary, a single card at the top says why and offers a button, with the transcript open right below it.
- The email, tasks and calendar event are in one Send menu. The transcript file, its link and images for the summary are in the “…” menu. Glossary suggestions stay in the left column.
- Notes are written while recording. A finished meeting no longer has a note field; the notes you made sit right below the overview and the slides.
- Slides captured during a call now show up on the meeting page, in time order, in both Summary and Transcript. Click a slide to enlarge it; the arrow keys switch slides. From there you can play the recording from that moment or jump to the transcript. While the recording plays, the slide that was on screen is highlighted.
- Slides are captured more often: Mostik looks at the call every 3 seconds instead of 10 and notices a new slide even when only the text changed. It keeps going when you leave the call for another desktop.
- Other apps no longer end up in the slides. Before, while the call was on another desktop, Mostik could capture a messenger you had open. Now only the call window is captured: in a browser while the call tab is open, in a messenger only when the call is in that messenger. If the messenger window shows your chats, Mostik needs your consent: turn slides on yourself or click “Capture here too” during the call. No call window, no slide.
- When slides aren’t being captured, Mostik says why, both during the recording and on the meeting page.
- You can move an extra slide to the Trash: open it and press ⌫ or the trash icon. Its text leaves search too. If it already made it into the summary, rebuild the summary.
- The summary uses slides from the whole meeting, not just the first twelve.
- Summaries are now written by the model on this Mac by default, if it is downloaded and you have not chosen another one. The transcript stays on your Mac. Mostik never turns on a model you turned off, and does not do this by itself on Macs with 8 GB of memory.
- When a meeting has no summary, it says why, with a button next to it: “Write on this Mac” or “Download the model”. Once the model is downloaded, the summary of that meeting starts by itself.
- From a meeting, the button for choosing a model now opens Settings → Meetings right at “Model for meetings” instead of Text. If the on-device model is not downloaded, you can download it there.
- The model is no longer loaded into memory in advance for meetings alone.
- Meetings now have readable names in Finder: “2026-12-29 — Budget sync” instead of “2026-12-29-171200”. Show in Finder opens the new `meetings-by-title` folder with that meeting selected. Rename a meeting and the name follows. The meeting folders themselves stay where they were, so search, agents and your scripts work as before.
- The Meetings tab is calmer. There is one “Record meeting” button at the top; “In-person meeting”, where your Mac works as a recorder, and “Transcribe a recording” are in the list at its arrow. Terms for the next meeting are gone: words from your glossary are used anyway. Meetings are grouped by day. The next meeting takes two lines, and a click opens its agenda and your prep note. A transcript that failed can be retried right from the list.
- A meeting being recorded has its own page: a large timer, Pause and Finish, with a note field below that takes one line and grows as you type. Return saves the note at the second you started typing it. The page also says what happens to the audio and slides, and the live transcript runs right below the note. On Macs with 8 GB of memory it is still off; you can turn it on here, and the draft starts from that point.
- Questions about meetings live in one place: the “Ask or find…” field above the list. The button next to the tabs is gone; ⌘K works from any tab.
- There is a new Recognition section: accuracy, developer settings and diagnostics. These used to be folded away in Privacy & Data → Advanced.
- “Second pass for terms” and “Tech terms in Russian speech” show how much their model weighs, and turning one on downloads it. The list of installed models is gone: models appear only when something is missing.
- Diagnostics shrink to a single “All good” line, or list only the problems. Details opens the full list.
- Learning from edits is always on, with no switch, even if you had turned it off. A word goes into the glossary only after you press Remember, and password fields are never read.
- “Keep the microphone ready” is gone: the microphone opens only when you start dictating.
- “Insert while polishing” appears only when the on-device model polishes your text.
- In Privacy & Data, the rows under “What leaves this Mac” now have their own switches, so you can turn sending on or off right there instead of going to another section. The cloud still turns on only after a warning and your consent.
- Meetings settings now follow the order of a meeting: before, during and after. The hints are clearer, calendar sources sit under the calendar setting, and your own scripts moved to For developers.
- When you leave a call, recording stops by itself. If 90% of the calendar meeting has passed, it stops right away. If less, or there is no calendar event, it stops after a minute, and you can cancel that. Return to the call and recording goes on. There is no switch. Before, recording could also stop at the calendar end time even while people were still talking.
- Call slides are captured by default if Mostik has Screen Recording access. If you already use Mostik, your earlier choice stays.
- “Recognise people by voice” downloads the voice model itself. Instead of three noise and echo modes there is one switch, “Remove echo when the call plays out loud”.
- General, Text and Agents no longer have collapsed blocks or greyed-out switches: you see only what works right now, with sub-options indented under their setting. Everything for developers is at the bottom of Agents.
- Choose the on-device model and it downloads by itself, with its size and Pause shown below the choice.
- Lists in Settings (“Add scenario”, “Add an app”, how long to keep things, microphone, voice) open in Mostik’s own popover instead of the system menu, which did not open on macOS 27.3.
- All other settings are still there and kept their values.
- The Glossary opens on My words. Adding a word takes one line: how it is spelled and, if needed, how it is heard. Below are the corrections you made twice and your words as a table. Importing from Handy, Wispr Flow, a CSV file or the clipboard is under “Import words…”.
- On the left you see how many words Mostik listens for and of which kinds, then My words, All words and “Where else to look for words”: the project, folders and calendar. A word’s icon has the color of its kind.
- The list of dictations shows which text didn’t reach the field, with a “not inserted” tag.
- The “…” button for dictations, meetings, speakers and tasks now opens Mostik’s own list instead of a system menu, which did not open on macOS 27.3. The whole button is clickable, and dictation details are visible right away.

## 0.1.21 — 2027-01-02

### Языки
- В окне установки больше нет подписи на русском и английском: остались значок, стрелка и папка, понятные на любом языке.
- Сообщение, надиктованное Claude Code посреди его работы, приходит с пояснением на английском, а не на русском. Отвечать Мостик просит на языке самого сообщения. Если очередь уже подключена, её скрипт обновится сам.
- Страница выпуска на GitHub начинается с полного английского текста, русский под ним.
- «Приватность» и «Безопасность» теперь есть целиком на английском и отдельно на русском.

### Память
- На Mac с 8 ГБ Мостик раньше освобождает память, когда её не хватает. Модель речи, загруженная при входе в систему или после пробуждения, выгружается через 3 минуты вместо 10, если вы так и не начали диктовать. Это около 1 ГБ. Следующая диктовка загрузит её снова.

English:
- The installer window no longer has a caption in Russian and English: just the icon, the arrow and the folder, clear in any language.
- A message you dictate to Claude Code while it is working now arrives with a note in English instead of Russian, asking it to reply in the language of the message. If the queue is already connected, its script updates itself.
- The release page on GitHub now opens with the full text in English, with Russian below.
- The Privacy and Security pages are now available in full in English, and separately in Russian.
- On 8 GB Macs, Mostik frees memory sooner when it runs short. A speech model loaded at login or after wake is released after 3 minutes instead of 10 if you have not dictated anything, which gives back about 1 GB. Your next dictation loads it again.

## 0.1.20 — 2027-01-01

### Безопасность и приватность
- Распознаванию речи сеть закрывает сама macOS. Диктовка, расшифровка встреч и модель на этом Mac работают в процессе, которому запрещены любые соединения, и Мостик проверяет запрет при каждом запуске. Модели качает и текст в Claude/Codex с вашего согласия передаёт отдельный процесс; звук он не получает.
- «Ничего не отправлять» в «Настройки → Приватность»: одним выключателем на паузу встают Claude/Codex, агенты, Google и Яндекс Календарь и ваша команда после встречи. Согласия и выбор моделей сохраняются.
- Срок хранения встреч и отдельно их звука: 30, 90, 180 дней или год. По умолчанию — всегда. Старое уходит в Корзину; перед первым удалением Мостик скажет, сколько встреч уйдёт.
- Вставленная диктовка больше не попадает в общий буфер Apple на iPhone и другие ваши устройства.
- Чужая программа больше не может подгрузить свой код в Мостик и работать с его доступом к микрофону: включена защита macOS Hardened Runtime.
- Настройки подскажут, если на Mac выключено шифрование диска FileVault.

### Обновление
- Мостик проверяет новую версию раз в час, а не раз в сутки. Раньше проверка, сорванная без сети (например, сразу после пробуждения Mac), откладывала следующую ещё на сутки.
- Скачанная версия ставится и тогда, когда экран заблокирован или погашен: ждать пяти минут без клавиатуры и мыши больше не нужно. Диктовку, встречу и звонок обновление по-прежнему не обрывает.
- В журнале видно, когда была проверка, чем она кончилась и чего ждёт скачанная версия.

English: macOS itself now blocks network access for speech recognition, checked at every launch; downloads and text you agreed to send go through a separate process that never gets audio. “Send nothing” pauses Claude/Codex, agents, online calendars and your after-meeting command in one move. Meetings and their audio can have a retention period (forever by default; old ones go to the Trash). Pasted dictation no longer reaches your other devices over Universal Clipboard. Hardened Runtime keeps other programs from loading code into Mostik. Settings tell you when FileVault is off. Mostik now checks for a new version once an hour instead of once a day. A check that failed offline, for example right after the Mac woke up, used to put off the next one by another day. A downloaded version also installs while the screen is locked or off, without waiting for five idle minutes; it still never interrupts dictation, a meeting or a call. The log now shows each check, its result and what a downloaded version is waiting for.

## 0.1.19 — 2026-12-31

### Распознавание
- Русская диктовка больше не превращается местами в английский перевод. Так бывало при включённом втором языке: Мостик выбирал язык по первой фразе, и если она длилась около секунды, мог принять русский за английский. Теперь он ждёт трёх секунд речи, а в диктовке короче меняет язык, только если почти уверен.

### Настройки
- «Основной язык диктовки» и «Второй язык» открывают список с поиском: язык можно набрать на нём самом, по-русски или по-английски. Группа «Язык» теперь выше, её не нужно искать прокруткой.

### Встречи
- Окно вопроса о встречах (значок справа от вкладок или ⌘K) сделано заново: одна крупная строка ввода и ответ с источниками под ней. Закрывается щелчком мимо, по Esc и повторным ⌘K.
- Окно сразу открывается на вопросе. Поиск точной фразы — рядом, переключателем «Найти фразу».

### Словарь
- Мостик предлагает запомнить слово на второй такой же правке, когда бы она ни случилась. Раньше обе правки должны были уложиться в 7 дней, и редкие слова он не предлагал никогда. Первая правка теперь ждёт на вашем Mac без срока: хранятся только сами слова, не больше 200 пар.
- Предложение без ответа не пропадает через неделю, а остаётся в «Словаре».

English: The window for asking about your meetings (the icon right of the tabs, or ⌘K) is redesigned: one large input line with the answer and its sources below. Click outside, press Esc or ⌘K again to close it. It opens ready for a question; “Find phrase” switches to exact search. Mostik offers to remember a word the second time you fix it the same way, whenever that happens. Both edits used to have to fall within 7 days, so rare words were never offered. The first edit now waits on your Mac with no time limit: only the words themselves, 200 pairs at most. A suggestion you have not answered stays in the Glossary instead of disappearing after a week. With a second language on, Russian dictation no longer turns into an English translation now and then: Mostik picks the language after three seconds of speech, not from the first short phrase. “Main dictation language” and “Second language” in Settings now open a searchable list: type the language in its own name, in Russian or in English. The Language group has moved up, so you no longer scroll to find it.

## 0.1.18 — 2026-12-31

### Распознавание
- В немецком тексте после последней точки больше не появляется лишняя «x», а вместо незнакомого модели знака не вставляется `<unk>`.
- Новая настройка «IT-термины в русской речи», по умолчанию выключена. Русскую диктовку распознаёт GigaAM-Dev: она чаще пишет Docker, README и JSON латиницей. Докачать нужно 7 МБ. Встречи расшифровываются как раньше.

English: German text no longer gets a stray “x” after the last period, and a character the model does not know no longer shows up as `<unk>`. New setting, off by default: “Tech terms in Russian speech”. Russian dictation then runs on GigaAM-Dev, which writes Docker, README and JSON in Latin letters more often. It is a 7 MB extra download; meetings are transcribed as before.

## 0.1.17 — 2026-12-28

### Языки
- Диктовать и расшифровывать встречи можно больше чем на 50 языках, а не только на русском и английском. Язык выбирается из списка в Настройках, при первом запуске и в плашке записи. На новом Mac сразу стоит язык системы.
- Немецкий, французский, испанский, итальянский, польский, нидерландский, чешский, словацкий, хорватский и румынский распознаёт Parakeet v3: на открытых записях он ошибается на 12–40% реже Whisper и весит 0,7 ГБ вместо 1,6. Русский остаётся на GigaAM, английский и остальные языки — на Whisper.
- Причёсывание, сводки встреч и ответы на вопросы пишутся на языке речи.
- Вместо «Русский и английский вперемешку» — «Второй язык»: любой из списка. Если для него нужна ещё одна модель, Мостик покажет её размер и кнопку «Скачать» здесь же.
- Модель для русского скачивается, только если вы диктуете по-русски. Русский голос и Яндекс Календарь видны тем, кто диктует по-русски или у кого macOS на русском.
- Правила речи, действия голосом и вторая проверка терминов пока работают на русском и английском. Для других языков Настройки так и говорят.

### Причёсывание
- Если две модели распознавания услышали разные слова, Claude или Codex выбирает верное по смыслу фразы. Нужны причёсывание через Claude/Codex и вторая модель, она скачивается в Настройках. Слова из словаря по-прежнему решаете вы.

### Обновления
- Новая версия скачивается сама и ставится, когда вы отошли от Mac, а Мостик ничего не записывает и не расшифровывает. Включать ничего не нужно.
- Когда новая версия готова, в меню вместо «Проверить обновления…» появляется кнопка «Обновить», а в окне Мостика — плашка. Если нажать во время диктовки или встречи, Мостик обновится, когда закончит работу.
- Окно о новой версии больше не выскакивает само поверх работы.

### Первый запуск
- На шаге «Универсальный доступ» одна кнопка: клавиша записи и вставка текста включаются вместе.
- На шаге «Сводки и чистый текст» видно, готов ли Claude Code или Codex. Если нет, Мостик говорит, что сделать, а «Проверить» обновляет ответ без перезапуска.
- «Запись экрана» включается кнопкой «Разрешить», а подпись «правый» больше не упирается в край клавиши.
- «Дальше» на первом шаге становится главной кнопкой, только когда модель распознавания скачана или уже скачивается: без неё диктовка не работает.
- У «Звука собеседников» нет кнопки «Открыть»: она вела в список, где Мостика ещё нет. macOS спросит сама при первой записи встречи.
- Пока модель скачивается, в проверке стоит значок загрузки, а не красный крестик.
- Запросы macOS на микрофон, звук встреч и календарь объясняют, зачем нужен доступ, на языке системы. Раньше пояснение всегда было на русском.
- Мостик заранее говорит, что перезапустится, когда вы дадите Универсальный доступ. Потом он возвращается на тот же шаг и пишет «Доступ получен». Раньше окно пропадало и открывалось уже на следующем шаге.

### Встречи
- Запись встречи больше не останавливается с «диск полон», если macOS на миг ответила, что места нет, а оно есть.

### Настройки
- «Второе распознавание терминов» говорит, если вторая модель не скачана: раньше переключатель был включён, но ничего не делал.
- Вторая модель для английского снова скачивается: автор убрал прежнюю версию с сервера, и загрузка не начиналась. Новая весит 0,7 ГБ вместо 2,5. Если прежняя уже стоит, делать ничего не нужно.

English: Dictation and meeting transcripts now work in more than 50 languages, not just Russian and English. Pick the language from a list in Settings, during setup or in the recording pill; a new Mac starts with its system language. German, French, Spanish, Italian, Polish, Dutch, Czech, Slovak, Croatian and Romanian use Parakeet v3, which makes 12–40% fewer mistakes than Whisper on open recordings and is a 0.7 GB download instead of 1.6 GB. Polished text, meeting summaries and answers come out in the language you speak. “Mixed Russian and English” is now “Second language”: any language from the list, with a Download button if it needs another model. The Russian model is downloaded only if you dictate in Russian, and Russian-only items no longer show up for everyone else. Spoken rules, voice actions and the second pass for terms work in English and Russian so far; Settings says so for other languages. When the two recognition models hear different words, Claude or Codex now picks the one that fits the meaning. This needs polishing through Claude/Codex and the second model, which you download in Settings. Words from your glossary are still your call. New versions now download by themselves and install when you are away from your Mac and Mostik is not recording or transcribing. When a version is ready, the menu shows an Update button instead of “Check for Updates…”, and the window shows a banner. Clicking it during a dictation or meeting updates Mostik once the work is done. The update window no longer pops up over your work. macOS prompts for the microphone, meeting audio and calendar are now explained in your system language, not always in Russian. Setup says in advance that Mostik relaunches after you grant Accessibility, and returns to the same step with “Access granted”. Setup now has a single button for Accessibility, which covers both the record key and pasting. The summaries step shows whether Claude Code or Codex is ready, says what to do if not, and Check refreshes the answer without a relaunch. Next becomes the main button on step 1 only once the speech model is downloaded or downloading. “Other side’s audio” no longer has an Open button that led to a list without Mostik in it. While the model downloads, the check shows a download icon instead of a red cross. Settings now say when “Second pass for terms” has no model to work with. The second model for English downloads again: its author had removed the old version from the server. The new one is 0.7 GB instead of 2.5 GB, and a copy you already have keeps working. A meeting recording no longer stops as “disk full” when macOS briefly reports no free space on a disk that has plenty.

## 0.1.15 — 2026-12-28

### Настройки и первый запуск
- «Что уходит с этого Mac» перечисляет всё: подключённых агентов, голосовую правку и действия голосом, отдельные сценарии с Claude/Codex, запросы к Google и Яндекс Календарю, свою команду после встречи. Раньше сводка писала «остаётся на этом Mac», даже когда расшифровки читал подключённый агент.
- Согласие на Claude/Codex больше не обещает, что в окнах агентов текст не причёсывается: он причёсывается и там. Если для встреч выбрана своя модель, строка «Заметки, сводка и задачи» называет её, а не модель диктовки.
- Загрузка моделей, начатая при первом запуске, продолжается после перезапуска Мостика, когда выдан Универсальный доступ. Язык диктовки выбирается до загрузки.
- Шаг «Сводки и чистый текст» помещается в окно и с раздельной настройкой. На последнем шаге сказано, что Мостик живёт в строке меню.
- «Отключить…» есть и у Claude Code, а не только у Codex.
- Справка перед встречей включается одной настройкой, предложения после встречи — другой. Раньше справке были нужны обе.
- Выключенный календарь больше ничего не запрашивает у Google и Яндекса и не запускает свою команду календаря. Вход и отмеченные календари остаются.
- Выключатель причёсывания в меню действует и на сценарии со своей моделью. Раньше сценарий с Claude продолжал отправлять текст в облако.
- Рабочие часы и выходные видны в Настройках всегда: по ним приходят не только подсказки агенту, но и справка с предложениями.
- Из исключений убран вариант «причёсывать»: он ничего не менял.
- Длинные пояснения и предупреждения в Настройках видны целиком.

English: “What leaves this Mac” now lists everything: connected agents, voice edit and voice actions, single scenarios that use Claude/Codex, Google and Yandex Calendar requests, and your after-meeting command. The cloud consent no longer claims agent windows are not polished. A model download started during setup continues after Mostik relaunches itself. The setup step for the language model fits its window, and the last step says Mostik lives in the menu bar. Claude Code has a Remove button. The pre-meeting brief has a single switch. Turning the calendar off now stops requests to Google and Yandex and the calendar command. The polishing switch in the menu also stops scenarios with their own model. Working hours are always visible in Settings. The “polish” exception, which did nothing, is gone, and long hints in Settings are no longer cut off.

## 0.1.14 — 2026-12-26

### Диктовка
- Щелчок по диктовке в меню Мостика вставляет её в поле, где вы работали, а не только копирует. В окне у каждой диктовки есть «Вставить», рядом осталось «Копировать». Правила те же, что у обычной вставки: поля паролей не трогаются. Если в поле выделен текст, он не затирается. Текст в любом случае остаётся в буфере.
- На плашке после отмены диктовки есть кнопка «Скопировать». Если текст ещё распознаётся, Мостик скопирует его, как только он будет готов.
- Если в записи от 5 секунд не нашлось слов, звук остаётся в истории, и её можно распознать снова. Раньше такая запись удалялась.
- Длинная диктовка не ждёт вторую модель, если та зависла или сильно опаздывает: вставляется текст основной. Раньше ждать приходилось до трёх минут.
- Если браузер не дал начать диктовку, на двойное нажатие плашка объясняет почему.
- Запись, начатую из меню, можно остановить клавишей диктовки.
- «Распознать снова» говорит, если распознать не удалось.

English: Clicking a dictation in the menu now pastes it into the field you were working in, and every dictation in the window has a Paste button next to Copy. Password fields and selected text are left alone, and the text always stays on the clipboard. The pill shown after cancelling a dictation has a Copy button; if the text is still being transcribed, it is copied as soon as it is ready. A recording of 5 seconds or more with no words found is kept in History so you can transcribe it again. A long dictation no longer waits for a stuck second model. A double tap refused in a browser now explains why. The dictation key also stops a recording started from the menu, and Re-transcribe tells you when it fails.

## 0.1.13 — 2026-12-26

### Диктовка
- Короткая диктовка, отменённая по Esc, больше не пропадает: Мостик распознаёт её после отмены и кладёт в историю с пометкой «отменена», откуда текст можно скопировать. Раньше сохранялось только то, что успело распознаться до отмены.
- Полоса после отпускания клавиши едет плавно. Раньше она сразу показывала около 80 %, прыгала на 95 % и исчезала: считалась вся запись, хотя большая часть уже распознана по ходу речи. Теперь полоса начинается с нуля, идёт по прогнозу оставшегося времени и одна на все этапы: распознавание, сверку и причёсывание.
- Быстрое двойное нажатие срабатывает, даже если Мак в этот момент занят. Раньше первое нажатие могло посчитаться удержанием, а второе пропадало.
- Если микрофон включается дольше обычного, плашка говорит об этом, а не показывает обычную запись. Когда запуск завис, Мостик пробует ещё раз. Если звука так и не было, вместо «Речи не слышно» написано, что микрофон не включился.
- Плашка снизу говорит, где искать отменённое: диктовку — в истории, запись встречи после отмены расшифровки — во «Встречах».

### Встречи
- Проигрыватель под расшифровкой. Встречу можно слушать целиком: пауза, ±15 секунд, ползунок, скорость до 2× без «мультяшного» голоса. Таймкод реплики запускает звук с этого места, звучащая реплика подсвечена, и расшифровка прокручивается за ней. Прокрутку можно выключить кнопкой «Следить за текстом».
- Импорт записей. «Открыть запись…» под кнопкой записи или перетаскивание файлов на список встреч: аудио или видео с диска (M4A, MP3, WAV, FLAC, OGG, MP4, MOV и другие) расшифровывается как обычная встреча, с разделением по голосам и сводкой. Несколько файлов встают в очередь. Из видео берётся только звук, исходник не меняется. WebM и MKV macOS не открывает — Mostik так и скажет.
- «Отменить правку» у говорящих. Переименование, объединение и перенос реплики можно отменить по шагам, до 20 шагов назад, в том числе после перезапуска.
- Вопрос при выходе. Если идёт запись, Mostik спрашивает «Остановить и выйти?», а если расшифровываются или импортируются встречи — предупреждает об этом. При выключении Mac вопроса нет: запись сохраняется и Mostik выходит.

### Распознавание
- Меньше мусорных английских слов в русском тексте. «Mhm», «Okay.», «Yeah.» и похожие вставки, которые модель слышит в паузах и шуме, чаще всего в конце, убираются из диктовок и расшифровок встреч. Русское «окей», кнопка «OK», вопрос «Okay?» и английская речь не меняются. Как услышала модель, по-прежнему видно в истории диктовки.

English: A short dictation cancelled with Esc is no longer lost: it is transcribed after the cancel and kept in History, ready to copy. The pill now says where a cancelled dictation or meeting recording is. The progress bar after you release the key now starts from zero and moves smoothly to the end instead of jumping from 80% to 95%. Also a player under the transcript (seek, ±15 s, up to 2× without pitch change; click a timestamp to play from there, the current turn is highlighted and followed). Import audio or video files as meetings, by button or drag and drop, with a queue. Undo for speaker edits, up to 20 steps, survives restarts. Quitting during a recording or while meetings are processing now asks first. The pill now says when the microphone is slow to start, a stuck start is retried, and a dictation with no audio says so. A quick double tap now works even when the Mac is busy. Stray English interjections (“Mhm”, “Okay.”, “Yeah.”) that the model hears in pauses are removed from Russian dictations and meeting transcripts.

## 0.1.12 — 2026-12-22

- Встреча больше не уходит на расшифровку дважды, если движок перезапустился в момент отправки: раньше она расшифровывалась два раза, а повтор после сбоя сгорал.
- Субтитры Teams или Slack, где вы только слушаете, больше не перебивают звонок Meet во вкладке браузера при выборе окна для «кто говорит».

English: A meeting is no longer sent twice to the engine after a restart. Listen-only Teams or Slack windows no longer override a Meet call in the browser when picking the call window.

## 0.1.11 — 2026-12-22

- Эхо собеседников из колонок вычитается из записи микрофона после встречи: их слова больше не попадают в ваши реплики. Если посреди встречи сменить вывод звука, запись следует за ним.
- Реплики, где говорящий определён неуверенно, чаще попадают на проверку. Короткие реплики сверяются с подсветкой окна звонка и с голосом. На очной встрече Мостик узнаёт ваш голос по отпечатку, если речи для него хватает.
- Звонок вне календаря больше не получает название и участников события, которое ещё идёт. Встречу можно переименовать, отвязать от события («Не эта встреча») или выбрать событие вручную. Если событие уже записано, Мостик спрашивает «Это …?».
- Отменённые встречи и диктовки можно восстановить. Звук встреч можно хранить сжатым. Живая расшифровка встаёт на паузу при перегреве, в режиме энергосбережения и при заряде батареи ниже 20 %.
- Поле «Спросить» отвечает по архиву встреч. Агент может предложить закрыть задачу, добавить термин в словарь, назвать говорящего или записать встречу, а решаете вы; по умолчанию предложения выключены. Перед встречей — короткая справка.
- В Claude Code и Codex Мостик ставится плагином, переход со старого подключения — одной кнопкой; для Claude Desktop есть пакет `.mcpb`. После обновления Мостик сам освежает уже установленный плагин Codex.
- Запись надёжнее: проверка места на диске, продолжение после сбоя, два звонка сразу, пауза при смене микрофона и во время сна Мака. MCP по умолчанию только на чтение.

English: Echo from speakers is removed from the mic track, uncertain speaker labels go to review more often, a call outside the calendar no longer inherits a running event, meetings can be renamed or detached from an event. Cancelled meetings and dictations can be restored, meeting audio can be stored compressed. New Ask field, opt-in agent proposals, Claude Code and Codex plugins, more reliable recording.

## 0.1.10 — 2026-12-11

- «Следующий пункт» начинает новую строку списка. «Открой кавычки» и «закрой кавычки» обрамляют текст русскими «ёлочками». Команды работают без языковой модели, в том числе при диктовке на английском.
- Для сценария диктовки можно выбрать открытое приложение или готовую настройку для Telegram, Outlook, Почты, Claude, Codex и Slack.
- Мостик учитывает время запуска записи, когда предлагает записать звонок или напоминает о событии календаря. В настройках теперь видны модель голосовой правки, назначение дополнительных моделей и отдельные параметры микрофона для диктовки и встреч.

English: Dictate lists and quotation marks without a language model. Create scenarios from open apps or templates. Recording reminders now account for a recording already starting.

## 0.1.9 — 2026-12-11

- Встреча за одним микрофоном записывает общий разговор и разделяет участников по голосам. В звонке именные субтитры уточняют подпись уже показанной реплики.
- Перед записью можно закрепить написания имён и терминов. При повторной расшифровке Мостик использует тот же словарь.
- Личные заметки привязываются к репликам. Незаконченный текст сохраняется в карточке. Черновик письма открывается из сводки и поручений, тему и текст можно отредактировать.
- ⌘K ищет реплики в архиве. Вопрос из карточки получает ответ с цитатами выбранной встречи. Календарная карточка показывает предыдущую встречу, когда совпадают название и ссылка на звонок.
- В настройках диктовки можно сравнить исходную фразу, пунктуацию и редактуру. При пробной диктовке можно исправить написание и повторить фразу. Для MCP доступен режим чтения.
- Распознавание русского языка использует локальную GigaAM v4. На компьютерах с предыдущей версией веса новой модели загружаются через управление моделями.

English: In-person recording with speaker separation, reusable meeting vocabulary, timestamped notes, editable follow-up email, transcript search, per-meeting questions with citations, dictation previews, a read-only MCP connection and local GigaAM v4 recognition for Russian.

## 0.1.8 — 2026-11-29

### Диктовка и встречи

- Плашка остаётся на экране до конца текущей диктовки, даже если в это время закончилась предыдущая вставка или голосовая правка. «Вставить сразу» принимает клик во время сверки. Смена языка или клавиши во время удержания сохраняет отпускание.
- Диктовка получает движок, пока повтор из истории ждёт вторую модель. Ошибка чтения WAV завершает запрос. При нехватке места Мостик сообщает о неполной аудиокопии.
- Остановка микрофона, открытие архива встреч и уборка истории меньше нагружают интерфейс. При продолжении встречи сохраняются прежние пометки. Запоздалые реплики не попадают в следующую встречу.
- Если календарное напоминание закрыло предложение записать звонок, карточка появляется, пока звонок идёт. В меню можно сразу выбрать «Записать локально».

English summary: dictation keeps its recording indicator across overlapping operations. Background verification no longer holds up a new dictation. Meeting suggestions, local recording, resumed bookmarks, and archive loading have been improved.

## 0.1.7 — 2026-11-28

### Диктовка

- Исправлен сбой английской диктовки, при котором Whisper повторял одну фразу. При обнаружении повтора приложение заново распознаёт этот фрагмент без текстовой подсказки.
- Словарные замены точнее обрабатывают обычные слова и убирают повтор части названия, которая уже есть рядом.

English: fixed a Whisper loop that could repeat a phrase in English dictation. Mostik retries the affected audio without a prompt. Glossary replacements better preserve ordinary words and avoid duplicating a part of a name already present in the text.

## 0.1.6 — 2026-11-20

### Встречи: имена собеседников
- Mostik подписывает собеседников по окну звонка: в десктопном Телемосте, по плашкам с именами на кадре, по субтитрам Zoom, Google Meet, Microsoft Teams и Slack. Учитывается и число участников.
- На встрече один на один имя берётся из календаря или из названия встречи. Mostik понимает названия вида «Тема / Имя», «Имя: тема», «Имя-Имя», с эмодзи и пометками в скобках.
- Имена по разговору: перед сводкой Mostik находит обращения по имени и самопредставления. Модель предлагает, кто есть кто, а Mostik проверяет ответ: имя должно быть среди приглашённых и звучать в разговоре дословно. Уверенные имена подставляются сразу, остальные приходят подсказкой «Это он / Не он». Если шаг не сработал, сводка всё равно готовится.

English: Mostik now names meeting participants from the call window (desktop Telemost, name plates on screen, Zoom, Google Meet, Microsoft Teams and Slack captions, participant count); in one-on-one meetings from the calendar or the meeting title; and from the conversation itself — greetings and introductions are matched against invitees and verified against the transcript. Confident names are applied, the rest are offered as suggestions. If this step fails, the summary is still produced.

## 0.1.5 — 2026-11-20

### Диктовка
- Первая диктовка после простоя больше не уводит Mac в своп: модели грузятся по очереди — сначала основная, затем Whisper, затем локальная модель причёсывания. Раньше все три грузились разом.
- Длинная диктовка не копит отставание на минуты: если основная модель отстала от речи больше чем на 20 секунд, проверка Whisper для этой записи отключается.
- После отпускания клавиши плашка показывает «Распознаю» с полосой: видно, сколько звука осталось распознать.
- Нажатие во время расшифровки или вставки больше не пропадает молча: плашка пишет «Новая запись — после вставки этой».
- Выход из приложения больше не роняет движок с отчётом о сбое.
- Плашка читается на любой подложке, в том числе в тёмной теме над белой страницей. Кнопки у слов под вопросом сжимаются до значков.

### Mac с 8 ГБ памяти
- Локальная модель причёсывания заранее не прогревается. Если она выбрана, «Проверка», Настройки и первый запуск предупреждают, что на таком Mac она тормозит диктовку и всю систему.

### Встречи
- Напоминание о встрече — за 1, 2, 5 или 10 минут, отдельной настройкой. Время до начала в карточке идёт вживую, после «Подключиться» напоминание исчезает.
- Конспект Телемоста распознаётся надёжнее, в том числе когда его включил организатор.

### Прочее
- Версия и «Проверить обновления…» — внизу левой колонки Настроек.
- В журнале видно, кто держит защищённый ввод: зависший экран входа отличим от настоящего поля пароля. Значение поля не пишется.

English: the first dictation after idle loads models one at a time instead of all at once, so 8 GB Macs no longer swap; long dictations drop the Whisper check when the main model falls more than 20 s behind; the HUD shows recognition progress after release and tells you when a press during transcription is queued; quitting no longer crashes the engine; the HUD stays readable on any background. On 8 GB Macs the local polish model is not pre-warmed and a warning is shown. Meeting reminders at 1, 2, 5 or 10 minutes; more reliable Telemost summary detection; version and “Check for Updates…” at the bottom of Settings.

## 0.1.4 — 2026-11-15

### Приватность
- В журналы и отчёты о сбоях больше не попадает вывод внешних программ. Если `claude`, `codex` или расшифровка встречи завершались ошибкой, в журнал писался хвост их вывода, а в нём мог оказаться текст диктовки или встречи. Теперь остаются тип ошибки и признаки сбоя.
- Сообщения об ошибках движка не пишутся в системный журнал macOS.
- Примеры в коде движка заменены выдуманными.

English: logs and crash reports no longer include the output of external tools (`claude`, `codex`, the meeting transcriber), which could contain dictated or meeting text when a run failed; only the error type and failure signs are kept. Engine error messages no longer go to the macOS system log. Examples in the engine code are now synthetic.

## 0.1.3 — 2026-11-15

### Диктовка
- На паузе в плашке есть кнопки «Вставить» и «Отмена». Пауза при удержании клавиши больше не отправляет текст.
- Причёсывание через Claude или Codex выбирается в настройках: «Сам», Claude или Codex. В режиме «Сам» Mostik берёт Codex, если вход в Claude истёк.
- Когда Mostik предлагает исправить слово неверно, можно ввести своё написание: кнопка «Своё…» есть в карточке над плашкой, в словах под вопросом и в предложениях словаря.
- Конец диктовки не обрезается: последние 50–100 мс и быстрое слово перед отпусканием клавиши попадают в текст.
- Если микрофон не запустился после смены устройства, Mostik переподключает его сам и говорит об этом в плашке. Раньше запись молча обрывалась.
- Язык короткой диктовки определяется верно и на только что запущенном приложении. Раньше английская фраза в первые секунды распознавалась как русская.
- Точка между предложениями не пропадает перед местоимением: «Я отправил отчёт. Его посмотрит Маша.»
- «Новая строка», «новый абзац» и «зачеркни» срабатывают как команды, только если отделены паузой с обеих сторон.
- Числа: «минут на десять-пятнадцать» не превращается в «10:15», «миллионы людей» и «прилетела сорока» остаются словами.
- Слова-паразиты вычищаются аккуратнее: «5 мм» и «Вариант Э» остаются на месте.
- Выход из приложения посреди диктовки не стирает её: звук и черновик остаются в истории.
- «Распознать заново» не затирает текст пустым результатом.
- «Вставить сразу» обрывает причёсывание и у Claude, и у локальной модели.

### Встречи
- Звук собеседников записывается с верной скоростью. Раньше при динамиках на 44,1 кГц дорожка системы выходила короче на 8 %.
- Смена наушников или колонок посреди встречи не останавливает запись звука системы и не сдвигает дорожки.
- В Телемосте Mostik не предлагает запись, если идёт конспект встречи, в том числе когда конспект включается через несколько секунд после входа.
- Эхо: короткая реплика собеседника больше не выбрасывает длинную вашу, а ваш голос из чужих динамиков не приписывается собеседнику.
- Пометки во время встречи сохраняются сразу и переживают падение приложения.
- Сбой записи на диск виден в плашке, а не только в системном журнале.
- Сроки задач читаются точнее: «средства» — не среда, «5.11» — пятое ноября.
- Календарь: повторяющиеся события с `BYSETPOS`, `UNTIL`, `EXDATE`, `WKST`, `RDATE` и поясами из Outlook.
- Google Календарь в сборке без прямого входа подключается через учётную запись Google в macOS: строка в настройках открывает «Учётные записи интернета».

### Надёжность и безопасность
- Движок запускается одним процессом при любой гонке перезапуска; команды, отправленные во время перезапуска, не теряются.
- Одна модель Whisper в памяти вместо двух при двуязычной диктовке.
- Одно повреждённое поле в настройках больше не сбрасывает все настройки.
- Автосводка встречи «только на этом Mac» не запускается без согласия на сводки.
- Команда внешнего календаря закреплена по содержимому файла: после его изменения Mostik спросит согласие заново.
- При переносе в «Программы» карантин снимается только с копии, совпадающей с запущенным приложением.
- Имена говорящих в звонке из браузера читаются только со страницы самого сервиса звонков.
- Приглашение в календарь с огромным интервалом повтора больше не роняет приложение.

English: pause now has Insert and Cancel buttons; polishing can be routed to Claude or Codex explicitly; a wrong spelling suggestion can be replaced with your own. The end of a dictation is no longer clipped, the microphone reconnects after a device change, and short dictations get the right language on a cold start. Meetings: system audio is recorded at the correct speed and survives an output device change; no recording prompt in Telemost while its own summary is on; better echo handling; marks survive a crash. Reliability: one engine process under any restart race, one Whisper model in memory, settings survive a damaged field, the calendar command is pinned by file content, quarantine is removed only from a matching copy.

## 0.1.2 — 2026-10-20

### Диктовка
- В Claude, Slack, VS Code и других приложениях на Electron Mostik теперь видит, дошла ли вставка. Раньше их поле не читалось, и итог вставки всегда оставался неизвестным.
- Если проверить вставку нельзя, диктовка остаётся в буфере, а прежнее содержимое буфера не возвращается. В плашке так и написано: «Вставлено · копия в буфере». Если текст не дошёл, его можно вставить ⌘V.
- Слово под вопросом предлагает заменить только тот кусок, где совпал термин словаря, а не весь фрагмент, на котором разошлись модели.
- Счёт «раз, два, три…» и «1, 2, 3…» больше не считается расхождением.
- В словарь не попадают фрагменты текста: знаки препинания по краям отрезаются, а числа без букв и фразы длиннее пяти слов не записываются.
- Меньше ложных слов под вопросом. Mostik не спорит с термином, который уже написан, и не заменяет термином соседние слова. Русское слово больше не «исправляется» на английское из файлов проекта: «видео» не становится video, а «истории» не становятся History.
- Слово под вопросом предлагается, только если вариант проверяющей модели звучит похоже на услышанное. Раньше, когда проверяющая сбивалась по фразе, в подсказки попадали непохожие пары вроде «выходятся» → Jira или «Сначала я проверяю, ты» → «Дверь открывали». Термин, уже написанный латиницей, не предлагается заменить кириллицей (Cloud Storage → клауд-сторадж), а к имени не добавляются соседние слова.
- Как писать число, решает правило «Числа цифрами», а не вопрос пользователю. «Восемнадцать» против «18» больше не становится словом под вопросом, и такую правку не предлагается запомнить. Правило теперь пишет цифрами и порядковые: «восемнадцатый» → 18-й, «двадцать первого» → 21-го, «до двадцать четвёртого октября» → до 24 октября, «в две тысячи двадцать шестом году» → в 2026 году. Однозначные («первый раз», «два варианта») остаются словами.
- Полоса «Сверяю» в плашке длинной диктовки движется плавно, а не стоит на одной ступеньке. Когда текст готов, она добегает до конца и только потом сменяется итогом.
- Mostik больше не падает, если быстро нажать клавишу диктовки несколько раз подряд при Bluetooth-наушниках. Раньше он перезапускал звук сразу по сигналу системы, пока macOS ещё перестраивала устройство, и это роняло процесс. Теперь перезапуск ждёт, пока устройство затихнет на 0,3 секунды.
- Словарь проекта стал чище. Обычные английские слова, написанные строчными (row, date, video), больше не считаются терминами и не занимают место в подсказке модели. Названия пакетов из манифестов (react, whisper) остаются. Слово после таймкода или метки с двоеточием («Спикер 1: Короче…») не принимается за имя человека, а папки расшифровок не сканируются. На рабочей папке с десятками проектов мусорных терминов стало вчетверо меньше.
- После вставки показывается одна плашка, а не две. Если словарь поправил слово, в самой плашке появляется «Вставлено · поправить слово ›». Карточка «Вы дважды поправили» встаёт на место плашки, в том числе если плашку перетащили.

English: fewer and better “unsure words”. A suggestion appears only when the second model’s variant sounds like what was heard, never swaps a Latin term for Cyrillic, and never argues about how a number is written. “Numbers as digits” now covers ordinals (“eighteenth” → 18-й, dates and years). Insertion into Electron apps (Claude, Slack, VS Code) is verified; when it can’t be, the text stays on the clipboard. One popup after insertion instead of two. The “Checking” bar moves smoothly and reaches 100 %. No crash on rapid key presses with Bluetooth headphones. Cleaner project glossary.

## 0.1.1 — 2026-10-17

### Словарь
- Термины из кода стали режимом для разработчиков и по умолчанию выключены — и в новой установке, и после обновления. Раньше Mostik брал словарь из репозитория, открытого в терминале или редакторе: тысячи имён из кода перетягивали русские слова и фразы в короткие английские термины. Теперь словарь собирается из ваших папок с документами и заметками, календаря и личного словаря. Включить: Настройки → Приватность и данные → Дополнительно → «Термины из кода»; там же автопоиск проекта и запасная папка. Если выбрать папку проекта в «Словаре», режим включится сам.
- В папках с документами Mostik больше не читает код: пропускает исходники (`.js`, `.py`, `.swift` и другие), вложенные репозитории и блоки кода внутри заметок.
- Mostik больше не запрашивает доступ к «Документам», «Рабочему столу» и «Загрузкам». Запрос шёл от поиска корня репозитория в папке, где запущен агент: при каждой диктовке, в окнах tmux и в голосовых объявлениях агента. Теперь этот поиск работает только в режиме для разработчиков, и подсказка к переключателю предупреждает о запросе macOS.

### Диктовка
- После диктовки остаётся одна всплывашка «N слов под вопросом». Вторая карточка, «Слово распознано не так?», появляется, только если сомнений нет.
- Исправление слова в Mostik попадает и в сам текст, если после вставки его никто не трогал. Mostik ждёт, пока вы вернётесь в то приложение, отменяет свою вставку и вставляет исправленный вариант. Если текст в поле успели изменить, Mostik его не трогает и пишет «Исправлено только в Mostik».
- Клик по подсвеченному слову в диктовке прокручивает к нему в списке «Слова под вопросом».

### Онбординг
- Вместо пары «Продолжить» / «Позже» осталась одна кнопка «Дальше». Убрана кнопка «Проверить всё подробно».
- Клавишу диктовки можно выбрать на последнем шаге. Там же стоит «Запускать Mostik при входе в систему», по умолчанию включено.
- Шаги про встречи и модель называются «Запись встреч» и «Сводки и чистый текст» и объясняют, что дают.

### Модель
- Вместо Claude Code подойдёт Codex: если Claude Code не установлен, сводки и чистка текста идут через `codex exec`. В интерфейсе этот вариант называется «Claude/Codex».

English: terms from code are now a developer option, off by default for new installs and updates. The glossary comes from your document folders, calendar and personal glossary; the repository open in your terminal or editor is no longer scanned unless you turn on Settings → Privacy & Data → Advanced → “Terms from code”. Document folders skip source files and code blocks. One popup after a dictation instead of two. Fixing a word also fixes the inserted text when it is untouched. Clicking a highlighted word jumps to its row. Onboarding has a single “Next” button and lets you pick the dictation key. Codex works as a fallback for Claude Code.

## 0.1.0, дополнения к опубликованной сборке — 2026-10-17

### Запуск при входе
- Mostik запускается при входе в macOS: галочка на последнем шаге первого запуска (включена) и переключатель в Настройках → Основное → Запуск. У тех, кто уже прошёл первый запуск, автозапуск тоже включён. Если macOS не дала включить или ждёт разрешения в «Объектах входа», это видно в Диагностике, с кнопкой в Системные настройки.

English: Mostik now opens at login by default — a checkbox on the last onboarding step and a switch in Settings → General. Existing users get it on too. Registration problems show up in Diagnostics.

### Имена говорящих
- Кроме Zoom, Mostik ищет говорящего в Google Meet и Телемосте. Meet читается в Chrome, Яндекс Браузере, Arc, Edge, Brave, Opera и Vivaldi, Телемост — в браузере и в приложении для Mac. Окно выбирается по приложению, которое держит микрофон; у браузера читается только окно со звонком. Разбор Meet сделан по дереву с реального звонка, разбор Телемоста — предварительный, до проверки на звонке. Safari и Firefox пока не поддержаны.

English: Speaker names now also come from Google Meet and Yandex Telemost (browser and Mac app) via Accessibility; only the call window is read. Telemost parsing is provisional until checked on a live call.

### Обновления
- Выпуски подписаны своим постоянным сертификатом «Mostik Release», а не ad-hoc: разрешения macOS (микрофон, Универсальный доступ, «Запись экрана», звук системы) переживают обновление. Apple Developer ID не нужен.
- Проверка обновлений включена всегда, раз в день: вопрос при первом запуске и переключатель в Настройках убраны. Ставится обновление по кнопке в окне Sparkle; перезапуск ждёт, пока идёт запись.
- Обновление, подписанное другим сертификатом, Mostik не ставит молча, а объясняет, какие разрешения пришлось бы выдать заново.
- Лента — `https://tonyprots.github.io/mostik/appcast.xml`, файлы — GitHub Releases; у каждой версии указана минимальная macOS.
- `settings.json` и манифест встречи получили версию схемы: новые версии читают файлы старых, миграции только вперёд. При обновлении набора моделей докачиваются только изменившиеся файлы.

English: releases are signed with a stable self-signed “Mostik Release” certificate, so macOS permissions survive updates; update checks are always on (daily), installs need a click; an update signed differently is refused with an explanation; settings and meeting manifests are schema-versioned.

### Карточка встречи
- «Записать» в предложении записать звонок и в напоминании о встрече стала кнопкой со стрелкой: по стрелке — «Записать локально», запись сразу помечена «Только на этом Mac» — расшифровка и кадры экрана не уходят в Claude, агентам, MCP и скриптам. Флаг стоит в манифесте с первой секунды, а не ставится вручную после начала. Карточка больше не обещает «всё останется на этом Mac» для обычной записи.

English: “Record” on the call suggestion and meeting reminder gets a dropdown with “Record locally”, which starts a recording already marked “This Mac only” (no Claude, agents, MCP or scripts).

### Кадры встречи
- Кадры окна звонка снимаются и у встреч «Только на этом Mac», по тому же согласию на встречу. Они остаются в папке встречи и в локальном поисковом индексе; в Claude, агентам и скриптам их текст не уходит — тем же правилом, что и расшифровка. Пометка встречи больше не уносит уже снятые кадры в Корзину.

English: call-window frames are now captured for “This Mac only” meetings too; like the transcript, they stay on the Mac and only the local model sees them.

### Меню строки меню
- Пункт «Записать голос» рядом с «Записать встречу»: запись без удержания клавиши, как двойное нажатие; второе нажатие останавливает. Во время записи — «Остановить запись» и таймер, справа — подсказка клавиши (⌥⌥). Текст вставляется туда, где стоял курсор до меню; если то приложение закрыли — текст в буфере, плашка говорит об этом прямо.
- «Проверить обновления…» нет в сборках без ленты обновлений (сборки разработчика и ad-hoc).

English: “Record voice” menu item (hands-free, pastes where the cursor was); “Check for Updates…” is hidden until a real update feed is set.

### Вкладка «Диктовка»
- Блок «Слова под вопросом» больше не дописывается в текст для агентов, настройка «Слова под вопросом — агенту» и флаг сценария убраны. Слова под вопросом решаются в истории: «Запомнить» сразу правит текст записи и пополняет словарь, новое «Отклонить» снимает отметку и больше не предлагает этот вариант.
- «Запомнить написание…» снимает отметку сомнения у записи — раньше она оставалась.
- «Подробности» записи переехали в меню «…»; у названия приложения нет приписки «ИИ-агент».

English: unsure words are no longer appended for agents (setting removed); accept fixes the entry text, new Dismiss stops suggesting the pair; saving a spelling clears the doubt mark; Details moved into the “…” menu.

### Встречи
- Календарь выбирается явно: «Настройки → Встречи → Календарь» показывает Google Календарь, Яндекс Календарь и Календарь macOS, по умолчанию не подключён ни один. У каждого — окно «Календари…»: Mostik читает только отмеченные ([docs/calendars.md](docs/calendars.md)).
- Google — вход в браузере (OAuth с PKCE, только чтение); Яндекс — по CalDAV с паролем приложения. Ключ Google и пароль Яндекса хранятся в связке ключей, в настройках — только логин и список календарей. События запрашиваются раз в 5 минут, повторы Яндекса разворачиваются на Mac.
- Календарь macOS больше не читается целиком: доступ к нему запрашивается только по «Календарь macOS → Выбрать…», читаются отмеченные календари. После обновления календари macOS нужно выбрать заново — сами они не подключаются.
- Для календаря без Google и CalDAV — «Ещё → Команда календаря»: файл, который печатает события в JSON ([docs/external-calendar.md](docs/external-calendar.md)). Запуск без оболочки и без ключей Mostik, раз в 5 минут, таймаут 20 с. Путь, вписанный в настройки не в Mostik, не запускается до подтверждения.

English: calendars are now an explicit choice — Google (browser sign-in, read-only), Yandex (CalDAV with an app password) and the macOS Calendar, none connected by default, each with a calendar picker. Secrets live in the keychain. macOS calendars are no longer read wholesale; after updating, pick them again. A calendar command (More → Calendar command) covers servers without Google or CalDAV.

### Выпуск
- `scripts/check-denylist.sh`: строки из закрытого списка не попадают ни в коммит (хук pre-commit), ни в историю и файлы (CI), ни в собранное приложение (`bundle.sh`, `release.sh`). Список хранится вне репозитория.

English: a private denylist check guards commits, history, CI and the built app; the list itself lives outside the repository.

## 0.1.0 — 2026-10-11

Первая версия.

### Диктовка
- Зажатый правый ⌥ или ⌥Space — текст вставляется туда, где стоит курсор. Распознавание на устройстве: GigaAM v3 для русского, Parakeet TDT v3 для английского, проверяющая Whisper Turbo MLX в отдельном процессе.
- Блок сомнений для агентных приложений (Claude Code, Codex, Cursor, терминалы с агентом, в том числе агенты под node): какие слова могли быть расслышаны неверно и что предлагается взамен.
- Доставка текста: проверка вставки, откат ⌃⌘Z, повтор ⌃⌘V, сырая расшифровка ⌃⌘R, Esc на любом этапе; в поля паролей не вставляет.
- Мышь, гарнитура, приглушение звука на время записи, тёплый микрофон (переживает смену Bluetooth → встроенный), экран «Проверка».

### Словари
- Личный словарь и словарь проекта из репозитория, календаря и папок с заметками; замены целыми словами.
- Обучение на правках после вставки, «Запомнить написание», импорт из Handy, Wispr Flow, CSV и буфера; автоопределение языка из выбранных.

### Причёсывание и голосовые команды
- Причёсывание локальной моделью (Gemma 4 E2B через MLX) или через `claude -p` после согласия: стили, правила речи, контекст поля, сценарии по приложению и сайту, перевод, задача агенту, защита от инъекции.
- Голосовая правка выделенного, команды-намерения ⌃⌘K: событие, напоминание или письмо черновиком.

### Встречи
- Запись своего микрофона и звука собеседников отдельными дорожками, пометки, пауза, живая расшифровка, режим «только текст», продолжение записи, ⌃⌘M.
- Расшифровка с говорящими, голосовая память по согласию, ремонт меток с прослушиванием.
- Сводки по шаблонам, протокол, задачи, рецепты и следующие шаги; вопросы по ходу встречи и подсказки; кадры окна звонка по согласию.
- Архив встреч файлами и через MCP: брифы, люди, темы, недельные сводки.

### Для агентов
- CLI `mostik`, MCP-сервер, скилл `/mostik` и хук SessionStart для Claude Code и Codex — установка по кнопке с просмотром изменений; вставка в панель tmux, озвучка хода агента.

### Прод-укрепление
- Пути к движку и Python без привязки к машине разработчика: движок ищется внутри `.app`, затем по переменным окружения.
- Автообновление на Sparkle 2 с подписанной лентой на GitHub Pages; приложение подписано собственным сертификатом «Mostik Release», поэтому разрешения macOS переживают обновления. Установка одной командой с проверкой подписи, `.dmg`, запуск при входе в систему (по умолчанию включён).
- Перезапуск упавшего движка, журналы в `~/Library/Logs/Mostik` с ротацией, локальные отчёты о сбое.
- Интерфейс на русском и английском без пропусков, подписи VoiceOver, сочетания окна (⌘, ⌘1…⌘3, ⌘W), контраст палитры не ниже 4,5:1 в обеих темах; стражи локализации, доступности и контраста в тестах.
- CI на GitHub Actions, лицензия MIT, `SECURITY.md`, `PRIVACY.md`.

### English summary

First release. On-device dictation for macOS that pastes at the cursor and marks words it may have misheard so you can accept or dismiss them; personal and project glossaries that learn from your edits; optional text polishing (local MLX model or `claude -p` with consent), voice edit and voice intents; meeting recording with separate tracks, speakers, summaries, minutes, tasks and a meeting archive; CLI, MCP server and skill for Claude Code and Codex. Production hardening: no machine-specific paths, Sparkle updates signed with the project's own certificate (permissions survive updates), one-command install with a signature check, launch at login, crash-safe engine restarts, local logs, full Russian and English UI, VoiceOver labels, WCAG contrast, CI, MIT license.

