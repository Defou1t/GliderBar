# Glider Bar

ArcheAge Classic addon by **Ako/Defou1t**.

A Minecraft-style hotbar of gliders. Scroll the mouse wheel over it and the picked glider is put on your back, so your usual glider key opens whichever glider you chose.

Хотбар глайдеров в стиле Minecraft: крутите колесо мыши над ним — выбранный глайдер надевается на спину, и ваша обычная клавиша глайдера раскрывает именно его. Описание на русском — ниже.

## Features

- Drag gliders from the bag onto the bar (up to 9 slots); right-click a slot removes it.
- **Mouse wheel** over the bar: next / previous glider. It is equipped where the wheel stops (~0.35 s), not on every slot scrolled through.
- Optionally **Shift / Ctrl / Alt + wheel anywhere** on the screen (chosen in the settings). While that key is held, mouse clicks reach only the bar, so pick a key you never click with.
- Left click on a slot: put it on now.
- Gold border: the glider is on your back and can be opened. Grey: being put on, or the "cannot open a glider yet" debuff (4622) is on you; the name below shows the seconds left.
- Never swaps in the air: while your height changes (gliding, falling, jumping) it waits for the landing.
- Follows a glider put on some other way (bag, action bar).
- **Empty back:** when nothing has been on your back for 15 seconds, the picked glider is put on again (or another one from the bar). A pack on your back is left alone. Can be switched off in the settings.
- **Settings**: Addons window → Installed → Glider Bar settings (or right-click the small button at the end of the bar): wheel mode, full bar or one cell, glider name on/off.
- Ctrl-drag moves the bar (Shift-drag when Ctrl scrolls).

The game's own action bar cannot be changed by addons; the bar is its own window.

## По-русски

- Перетащите глайдеры из сумки на бар (до 9 ячеек); правый клик по ячейке — убрать.
- **Колесо мыши** над баром — следующий / предыдущий глайдер; надевается там, где колесо остановилось.
- По желанию **Shift / Ctrl / Alt + колесо** в любом месте экрана (в настройках). Пока клавиша зажата, клики мышью доходят только до бара — выберите клавишу, которую не жмёте с мышью.
- Золотая рамка — глайдер на спине и его можно открыть; серая — надевается или висит дебафф 4622 (под баром — сколько секунд осталось).
- В воздухе глайдер не меняется — аддон ждёт приземления.
- **Пустая спина:** если на спине 15 секунд ничего нет, аддон снова надевает выбранный глайдер (или другой с бара). Пак на спине не трогает. Отключается в настройках.
- **Настройки**: окно Addons → Installed → настройки Glider Bar (или правый клик по кнопке в конце бара).
- Ctrl + перетаскивание двигает бар.

## Data

`Documents\AAClassic\Addon\glider_bar_data.lua` (outside the addon folder, updates never touch it); `glider_bar_debug.lua` holds the last actions for troubleshooting.
