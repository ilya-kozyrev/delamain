# DelamainLive.saver на Metal: спецификация порта WebGL-города (срез S0)

Статус: **предложение**, не принято владельцем. Анализ, кода рендерера здесь нет.
Источник: ветка `agent/metal-spec` от `4aa6d64` (= `claude/city-1-1-0`, PR #177), файлы `viz/viz.html`,
`viz/assets/gl/*.js`, `viz/assets/live/*.js`, `viz/assets/map/mapcity.js`, `viz/*.go`, `viz/saver/*.swift`.
Машина проверки: Apple M5 Pro, macOS 26.6.2 (25G83), Metal 4, экран 3456×2234.
Решение владельца, на котором всё построено: в saver нативный рендерер Metal (Swift, `CAMetalLayer`), **не** `WKWebView`
(legacyScreenSaver прячет WKWebView, rAF 0 Гц; нативный rAF-шим работает, но ест ~95 % ядра). Старый Swift-saver
(`viz/saver/*.swift`, Core Animation) остаётся запасным, когда сервер недоступен.

Цель: `DelamainLive.saver` показывает тот же город, что `/?map=1&live=1&lang=ru&follow=1`.

---

## 0. Коротко

Что рекомендует документ (каждое решение разобрано ниже, с причиной и ценой ошибки):

1. **Сначала проверить хост (S1), остальное не начинать до результата.** Никто ещё не видел `CAMetalLayer` внутри
   `legacyScreenSaver` на macOS 26. Если он там не композитится или не тикает, весь порт бессмыслен.
2. **Статическую геометрию не портировать, а запекать при сборке**: `bake.mjs` запускает *настоящий* `main.js` в Node под
   записывающей заглушкой WebGL2 и сохраняет ровно те буферы, которые браузер отдаёт в GPU (`city.bin`), плюс таблицы для
   симуляции (`sim.json`). Зонд это подтвердил: 0,5 с в Node, 21,3 МБ буферов, 251 868 треугольников. earcut в Swift не нужен.
3. **Симуляцию (полёты, машины, вспышки, фейерверки, окна) портировать в Swift**, детерминированно, с тестами паритета в
   Node без браузера. JavaScriptCore отклонён: страница связана с DOM, JIT в хосте не гарантирован.
4. **Metal рисует только город; тексты (HUD, ростер, тикер, подписи районов и хабов) рисует Core Animation поверх**,
   синхронно с кадром Metal (`presentsWithTransaction`). Это переиспользует подход и код старого saver.
5. **Одна симуляция и один Feed на процесс, рендер на каждый видимый view; симуляция шагает фиксированно по 1/60 с, кадр
   рисуется 30 раз в секунду.** Хост создаёт два полноэкранных view на процесс; скрытый не рисуется.
6. **Шейдеры — исходник MSL в бандле, компиляция при запуске** (`makeLibrary(source:)`). Сборка остаётся `go` + `swiftc`
   (+ `node` для запекания); загружаемый Metal Toolchain не нужен.

Пять главных рисков — в §4.3. Попутно найден дефект web (`celebrations.js:214`, NaN в окнах при релизе) — §6.
Документ прошёл одно независимое техническое ревью (вердикт «принять с исправлениями»); все 10 исправлений внесены:
проверка S1 «видно на экране», painter двумя потоками, часы от старта, зависимости срезов и раздельные библиотеки
шейдеров, ключ pipeline и кольцо для всех динамических данных, допуски вместо хешей, детерминированная live-страница
и заранее заданные пороги, загрузка текстур через vImage, `roofFaces` в `sim.json`, небо вместо мелькания `legacy`.

---

## 1. Инвентарь: что рисует страница

### 1.1 Режим, который портируем

`?map=1&live=1&lang=ru&follow=1` при загрузке ставит вид «Активность» (`growth.js installGrowthUI`, `mode='activity'`).
Отсюда три следствия, важные для объёма работ:

- `createGPUCity(canvas,{auto:false,controls:false})` (`live.js:18`): нет панорамы, зума, пробела, `padMesh` не рисуется
  (`if(auto)draw(padMesh)`, `main.js:185`) — площадки рисует `runtime.js drawPads` через painter.
- `growth.set(city, enabled=false, districtTone=false)`: тонировка районов, заливка участков (`growthGround`), границы
  районов, `project-identity.js`, перекраска при росте района и `capture-response.js` (пожары, полиция, дым) **не активны**:
  `capture-response.js:184` выходит, пока `districtsVisible` ложно.
- Но `growth.point()` работает и в «Активности»: здания поднимаются по `plotOwners[].level` из `/city` (×0,09 высоты за
  уровень, `growth.js point`), а хабы — по контексту сессии (`hubHeightFactor`). Это **must-have** (см. §3.6).

Значения «нужно в saver»: **must** — без этого город не тот же; **nice** — можно позже; **out** — интерактив или режим
«Районы», в saver не нужен (нет панорамы, зума, выбора, подсказок, демо-панели).

### 1.2 Кадр WebGL по порядку (`main.js:266 frame`)

```
CPU, каждый кадр:
  aq.update → aq.draw: painter.reset; машины, площадки, кольца, змейки, свет прибытия, посадки, тревоги,
                       такси, celebrations, district-work (всё в painter)            runtime.js:247, :280
  live.updateWindows + districtWork.update + celebrations.update → состояние 6333 окон  live.js:32
  hubLights.draw(painter); painter.upload                                             main.js:266
Проход 1  «glow»  FBO 960×540, RGBA8 + DEPTH_COMPONENT16, без MSAA                     main.js:175-177, :192
  scene(emission=1) → fog (ONE,ONE, без глубины)
Проходы 2–5  размытие, полноэкранный треугольник, без смешивания
  blurH 2/960: glow→temp; blurV 2/540: temp→glow (узкое)
  blurH 10/960: glow→wide; blurV 10/540: wide→temp (широкое)
Проход 6  canvas W·dpr × H·dpr, MSAA 4×, глубина 24 бит
  scene(emission=0); затем без глубины, ONE,ONE: combine(glow), combine(temp)
Проход 7  selection — только при выборе/наведении (out)

scene(e) (main.js:182):  clear (0,0,0,1)
  [только e=0] ground — небо-градиент, без глубины
  terrain (solid, terrainFade=1) → reflections (ONE,ONE, depthMask off) → [capture] responseWater
  → roads (traffic[308]) → city (growthMesh||cityMesh) + hubMesh → [только pilot] padMesh
  → windows (instanced) → ads (11 квадов) → hologram (SRC_ALPHA,ONE) → painter: батчи, у которых glow == (e>0)
```

Важно: «мягкие» батчи painter (режимы 1, 2, 3, 8, 10) рисуются **только** в проходе glow при 960×540 и попадают в кадр
только через размытие и `combine` (дважды по 0,9). Резкие — только в основном проходе.

### 1.3 Программы `main.js` и спутников

| # | Программа (строка) | Вход вершин (stride) | Uniforms | Смешивание / глубина | Проходы | Данные | Saver |
|---|---|---|---|---|---|---|---|
| 1 | `ground` (46) | нет, `gl_VertexID` | `camera` | нет / выкл. | основной | — | must |
| 2 | `solid` для terrain (21) | pos3 col3 (24 B) | `camera, objectOffset=(0,0), objectGain=1, emission, terrainFade=1` | нет / LEQUAL, запись | оба | статика | must |
| 3 | `solid` для city/hub (21) | то же | `terrainFade=0` | то же | оба | статика + подъём зданий | must |
| 4 | `reflectionProgram` (97) | pos3 local2 col3 detail2 (40 B) | `camera, time` (0 при reduce motion) | ONE,ONE / тест, без записи | оба | статика, анимация во фрагменте | must |
| 5 | `roadProgram` (33) | pos3 col3 roadId1 centre2 (36 B) | `camera, traffic[308], emission, terrainFade=1` | нет / LEQUAL | оба | статика + 308 float на кадр | must |
| 6 | `win` (36, 43) | uv2 на вершину; на экземпляр origin3+axes4 (28 B), state4 (16 B, каждый кадр), timing3 (12 B) | `camera, time, impulse=-1, emission` | нет / LEQUAL | оба | 6333 экземпляра | must |
| 7 | `adprogram` (50) | pos3 uv2 (20 B) | `camera, art` | нет / LEQUAL | оба | 11 квадов, кадр рекламы по времени | must |
| 8 | `hologram.js` | corner2 | `camera, center, time, emission, art` | SRC_ALPHA,ONE / тест, без записи | оба | 1 квад, `holo.png` | must |
| 9 | `painter.js` | pos3 rgba4 uv2 mode1 (40 B) | `camera, art` | SRC_ALPHA + ONE («lighter») или ONE_MINUS_SRC_ALPHA / тест, без записи | glow-батчи в glow, резкие в основном | каждый кадр | must |
| 10 | `fogProgram` (112) | pos3 local2 col3 (32 B) | `camera` | ONE,ONE / выкл. | только glow | 11 пятен у рекламы | must |
| 11 | `blur` (52) | полноэкранный | `art, direction` | нет | 4 раза, 960×540 | — | must |
| 12 | `combine` (54) | полноэкранный | `art` | ONE,ONE / выкл. | основной ×2 | — | must |
| 13 | `selection.js` mask/edge | pos3 / полноэкранный | `value; silhouette, depths, pixel, tint` | ONE,ONE | по выбору | — | out |
| 14 | `workHalo` (21e286c) + `win` на `workVao` | uv2; экземпляр как у `win` (28/16/12 B), свой малый буфер | `camera` (`win`: как в 6) | ONE,ONE / тест, без записи; `win` — как в 6 | `workHalo` только основной | окна работающего района, только при `workCount > 0` | must, **S7** |

14 программ = 28 шейдеров (на `4aa6d64` зонд перехватил ровно 26 `shaderSource`; `workHalo` добавлена в 21e286c, §4.4).
Кадр без painter и без работы района — 42 вызова отрисовки (у статики их число не изменилось).

### 1.4 Структура GLSL (то, что переносится в MSL дословно)

Общий перенос в клип (`main.js:20`), координаты сцены — пиксели 1800×780 исходника, `y` вниз, `z` — глубина:

```glsl
uniform vec4 camera; // (view.x, view.y, scale/widthCss, scale/heightCss)
vec4 project(vec3 p){return vec4((p.xy-camera.xy)*camera.zw*vec2(2.,-2.)+vec2(-1.,1.),p.z,1.);}
```

Глубина задаётся данными, не матрицей: `depth(layer)=.75-1.5*layer/maxLayer` (`maxLayer`=19165); земля .97/.95, вода с
отражениями .96, улицы .94/.93, painter по умолчанию −.97, голограмма −.9, тревоги −.98, окна `depth(l)-.000002`,
реклама `depth(l)-.00001`.

`solid` fragment (`main.js:23-30`): цвет вершины → затухание к небу у краёв исходного кадра 2000×1125 (поворот сетки на
матрицу `mat2(.795191,.606359,-.606359,.795191)`, `smoothstep(0,70,...)`, вес `terrainFade`) → небо
`(6,6,16)+haze·(16,6,30)` → виньетка `clamp(1.06-pow(len,3)·.6,.3,1)` → при `emission>0` гасит тёмное:
`c*=smoothstep(.15,.55,max(c))`. Окна используют тот же фрагмент с `·(emission>0?.06:1)`.

Окна (`main.js:36-42`): угол `origin.xy+uv.x·axes.xy+uv.y·axes.zw`; `life=state.a`; `life<0` → редкое мигание
`step(mod(time+timing.x,13),.16)·timing.y`; импульс пробела (pilot); `col=state.rgb·max(0,life)`; `life<=0` → вершина за
экраном `(3,3,3,1)`. В live-режиме `updateWindows` каждый кадр выставляет `state` с CPU, ветка `life<0` не срабатывает.

Отражения (`main.js:97-110`): `sway`, `wave=sin(uv.y·151+…)`, `glint=pow(.5+.5·wave,10)…`, хвост
`mix(pow(1-uv.y,1.45), exp(-bank²)·smoothstep(0,.18,uv.y), shore)`, итог `col·a·.78` аддитивно.

Туман рекламы (`main.js:112`): `a=exp(-r·5)·smoothstep(1.,.6,r)`, `col·a·.15`.
Blur: 5 выборок, веса .227027 / .316216 / .070270, смещения 1.384615 / 3.230769 × `direction`.
Combine: `max(0, tex.rgb·.9 + dither)`, `dither=(fract(sin(dot(gl_FragCoord.xy,(12.9898,78.233)))·43758.5453)-.5)/255`.
Ground: мировая точка `camera.xy+vec2(uv.x,1.-uv.y)/camera.zw`, тот же градиент неба.
Голограмма (`hologram.js`): квад ±57 у `S.sq` со смещением `(3·sin(.68t), −57−7·sin(1.05t))`, `z=-.9`;
`alpha=smoothstep(.035,.42,max(c))·.64`, развёртка `.88+.12·sin(uv.y·420−.65t)`, в glow ×.55.

### 1.5 `painter.js`: векторный painter на GPU

API повторяет Canvas 2D: `save/restore, translate/scale/rotate, beginPath/moveTo/lineTo/closePath/arc/ellipse,
fill/stroke/fillRect, createRadialGradient/createLinearGradient+addColorStop, drawImage`, свойства
`fillStyle, strokeStyle, lineWidth, globalAlpha, globalCompositeOperation ('lighter' = аддитивно)` и собственное `depth`.
Дополнительно: `ribbon(points,c,widths,alphas,mode)` (лента со скруглёнными стыками и концами), `trail` (две ленты: мягкий
ореол ×3 ширины и резкая сердцевина), `uplight` (свет снизу по стене), `smoke`, `drawImageOutline`.

Тесселяция на CPU: многоугольник — веер треугольников `[0,j,j+1]` (earcut не используется), эллипс — `n=max(12,…)`
точек; полный круг без поворота и без градиента — один квад в режиме 7 (сглаженный круг в шейдере). Вершина 10 float.
Батч = непрерывная серия с одинаковыми `(texture, lighter?, glow?)`; порядок отрисовки = порядок вызовов. Бюджет —
2 097 152 float (209 715 вершин, 8 МБ), при превышении исключение.
Каждый батч в web — отдельный `drawArrays` (`painter.js:74`), а мягкий/резкий меняются внутри одного `trail`
(`painter.js:65`): у 230 машин это ≈ 460 батчей, у фейерверка на пике — тысячи. Порт пишет два потока (мягкий и
резкий) и делит батч только при смене текстуры или смешивания внутри потока: порядок в каждом проходе тот же, вызовов —
единицы (§3.1).

| Режим | Откуда | Фрагмент | Проход |
|---|---|---|---|
| 0 | заливка сплошным цветом | `c` | основной |
| 1 | радиальный градиент | `a*=pow(max(0,1-|uv|),2)` | glow |
| 2 | линейный градиент | `a*=clamp(1-uv.y,0,1)` | glow |
| 3 | `drawImage` с `im.gpuBeam` | конус луча | glow; **не используется** (`gpuBeam` нигде не задаётся) |
| 4 | `drawImage` | `c*=texture(art,uv)` | основной |
| 5 | `uplight` | `a*=pow(clamp(uv.y),1.7)` | основной |
| 6 | `drawImageOutline` | контур альфы | основной; только наведение → out |
| 7 | круг (см. выше) | `a*=1-smoothstep(1-fwidth(r),1,r)` | основной |
| 8 | лента-ореол (`stroke` при `lineWidth>2` и `α<.5`; ореол `trail`) | `a*=exp(-3v²)·smoothstep(1.,.8,|v|)` | glow |
| 9 | резкая лента (по умолчанию) | `a*=1-smoothstep(1-max(fwidth(v),.05),1,|v|)` | основной |
| 10 | мягкий конец ленты режима 8 | `a*=exp(-3|uv|²)·smoothstep(1.,.8,|uv|)` | glow |
| 12 | дым пожара | fbm-шум | основной; только «Районы» → out |

Везде `if(a<.002) discard`. Градиент упрощён уже в web: берётся цвет самой непрозрачной остановки, спад аналитический.

### 1.6 Модули эффектов

| Файл | Что даёт картинке | Как рисует | Когда | Saver |
|---|---|---|---|---|
| `main.js` | статический город (§1.2–1.4), анимация рекламы, отражения, голограмма, bloom, подъём хабов (`hubHeights`, 3 с, не чаще раза в 10 с, `settle`) | собственные программы | всегда | must; `padMesh`, `selection`, импульс, колесо/перетаскивание — out |
| `painter.js` | вся динамика | §1.5 | всегда | must (режимы 3, 6, 12 — out) |
| `lighting.js` | яркость улиц по трафику (EMA 3 мин → `traffic[308]`, ширина не меняется), стены, освещаемые прибытием (радиус 45, видимость по рёбрам), потолок света на здание (`ARRIVAL_CEILING=2.5`), лимит посадок (4 одновременно, бюджет 2) | uniform + данные для painter | всегда | must |
| `hubs.js` | у открытого хаба: кольцо у основания (режим 9 + радиальный пул), подсветка стен снизу `.32` + рёбра, контур крыши, световой столб (uplight `.8` + градиент), шпиль 30–40, маяк (пульс ~3 с цветом проекта; золото раз в секунду при открытых вопросах владельца); высота хаба 1,5×…2,4× по контексту, ≤0,9 владельца | painter, глубина стен | открытые хабы | must |
| `growth.js` | `displayColour` (подъём яркости цвета проекта), `liftPoint`/`point` (подъём зданий), `setHubScale` | CPU | всегда | must; `hueColour`, `fadePlan`, `installGrowthUI`, `growthGround` — out |
| `flight.js` | маршрут такси: одна кубическая кривая в метрике 2:1, высота над препятствиями, 7 вариантов изгиба, `settle` квинтика | CPU | при вылете | must |
| `runtime.js` | 230 наземных машин со шлейфами (красный вверх по экрану, жёлто-белый вниз); 58 посадочных площадок S/M/D (точки, мигают при занятости); такси: стоянка, подъём, полёт, зависание, спуск, спрайты 6 видов, свечение, двигательные шлейфы из точек `THRUST`, контейнер с грузом; кольца вылета; неоновые «змейки» по крышам; свет прибытия на стенах + импульс по окнам; посадка (вспышка, кольца, столб, искры, раскрытие контейнера); голограммы тревог QUESTION/BLOCKED/упавший EXIT | painter + состояние окон | всегда | must; `demo`, `response` (capture) — out |
| `celebrations.js` | фейерверки PR открыт / смёржен / релиз над главным участком проекта, волна света по фасадам, отражение в воде, послесвечение, вспышка окон при релизе | painter + окна | событие в `/state.celebrations` не старше 2 мин | must; демо-цикл, подпись DEMO, панель — out |
| `hologram.js` | рыба-голограмма над площадью | своя программа | всегда | must |
| `selection.js` | контур выбранного здания | свои программы | выбор/наведение | out |
| `live.js` | связь страницы и GPU: размещение хабов, камера (`fit`, `cameraView`, `clampCamera`), редкие окна (≈26 пробуждений/с, каскады), окна башен по теплу района, неоновая вывеска хаба, список хабов и их высоты | CPU + 2D canvas | всегда | must; `demoAlerts`, `alertHit/alertLines` — out |
| `district-work.js` | «здесь идёт работа»: доля тёмных окон проекта, подсветка стен и рёбер крыш, дымка, мерцание крыш, искры, штрихи по улицам; уровень 0–3 по числу работающих агентов, дыхание 5 с | painter + окна | есть работающие агенты у проекта с территорией | must |
| `district-demo.js` | тестовый стенд | DOM | `panel=1` | out |
| `district-boundary.js` | контуры районов | CPU | только «Районы» | out |
| `project-identity.js` | привязка зданий к проектам для тона | CPU | только «Районы» | out |
| `capture-response.js` (+ `capture-router-worker.js`) | захваты: пожар, дым, полиция, вода | painter | только «Районы» | out |
| `demo-panel.js` | панель кнопок | DOM | `panel=1` | out |

Опора за пределами `assets/gl`: `assets/live/model.js` (тепло районов, полураспад 480 с, теги `pace`/`watchdog`
исключены), `assets/live/alerts.js` (тревоги), `assets/live/render.js LiveCity` (история 168 ч, прогрев тепла, PRNG
`mulberry(14814)`), `assets/live/aquarium.js AquariumLiveCity` (`event`, `bumpHub`, `restoreAlerts`, `world`),
`viz.html` (машины/стадии/хабы/кабины из `/state`, `onLine`, `focus`/`moveCamera`, `cityProject`, `loadCity` раз в 60 с,
HUD, ростер, тикер). Всё это — must, кроме интерактива.

### 1.7 Что рисуется поверх WebGL (2D canvas и DOM)

| Элемент | Источник | Saver |
|---|---|---|
| Бренд DELAMAIN, строка машин и счётчиков | `viz.html hud()` | must |
| LIVE / REPLAY | `#mode`, `showMode` | must |
| Легенда (хаб / claude / codex / владелец) | `#legend` | must |
| Ростер хабов и кабин | `renderRoster` | must, без выбора и наведения (как старый saver) |
| Тикер: 6 последних строк журнала с затуханием | `tick()` | must |
| Названия районов: цвет района, α .42, шрифт `600 13/√z` в мировых единицах | `runtime.js names` | must |
| Неоновая вывеска открытого хаба: тёмная подложка, рамка, свечение `shadowBlur 6+6a`, золото при вопросах, выноска при сдвиге, обход HUD | `live.js:38 hubSign` | must (обход — nice) |
| Табличка владельца и закрытых хабов | `mapcity.js:259 drawSign` | must; якорь через hit-test моделей mapcity — см. §6 |
| Кнопки вида/слежения, выбор стиля, «Активность/Районы», демо, подсказки | DOM | out |

### 1.8 Текстуры

| Файл | Размер | Где |
|---|---|---|
| `gl/art/ad-wide-{split,bars,circle,wave}.png` | 152×84 RGBA | реклама; смена кадра `floor((t+i·.71)/(3.8+i·.137))%4` |
| `gl/art/ad-tall-{circle,split,chevrons,disc-block}.png` | 96×160 (один 96×158) RGBA | то же |
| `gl/art/c-{a,b}-{s,m,l}.png` | 256×256 RGBA | такси: `a` — не claude, `b` — claude; s/m/l по модели (`haiku|mini|flash|lite|fast` / средняя / `astra|opus|fable|pro`) |
| `assets/holo.png` | 512×512 RGB, ICC sRGB | голограмма |

Все с mip-уровнями, `LINEAR_MIPMAP_LINEAR`, `CLAMP_TO_EDGE`, без премультипликации (по умолчанию WebGL).

### 1.9 Статика и динамика

- Статично (один раз): terrain, улицы, город, площадки pilot, геометрия окон, реклама, отражения, туман, голограмма.
- Редко (при `/city` раз в 60 с и при росте хаба): подъём зданий; препятствия полёта (`raiseClearance`); стены прибытия.
- Каждый кадр: `traffic[308]`, состояние 6333 окон (100 КБ), камера, время, painter (обычно 50–120 тыс. вершин,
  предел 210 тыс.; оценка по коду: 230 машин ≈ 53 тыс., такси ≈ 1,2 тыс. в полёте; пики — фейерверки).

### 1.10 Замеры зонда (scratch, вне репозитория)

Настоящий `main.js` запущен в Node 22 под записывающей заглушкой WebGL2 (`createGPUCity(canvas,{auto:false})`,
холст 1728×1117 CSS, dpr 2):

| Буфер | Вершин / экз. | Байт |
|---|---|---|
| terrain (вода, суша, берег, основа улиц, 5249 деревьев) | 424 164 | 10 179 936 |
| roads (световые ленты) | 230 688 | 8 304 768 |
| city (16 314 квадов + 27 двенадцатиугольников + 139 линий) | 100 752 | 2 418 048 |
| windows: экземпляр / состояние / тайминг | 6 333 | 177 324 / 101 328 / 75 996 |
| reflections, fog, ads, hologram | 252, 66, 66, 6 | 10 080, 2 112, 1 320, 48 |
| padMesh (только pilot) | 7 740 | 185 760 |

Итого статики 21,3 МБ, 251 868 треугольников, построение 526 мс. Камера «домой» при 1728×1117: `z=1, x=296.67, y=0`
(экран 16:10 обрезает город по бокам, заполняя высоту).

---

## 2. Данные

### 2.1 `scene.json` (5,67 МБ)

| Ключ | Форма | Размер | Нужен saver |
|---|---|---|---|
| `w, h` | 1800, 780 | — | sim |
| `commands` | 16 480 × `["p", pts, rgb, layer]` или `["l", pts, rgb, layer, width]` | 1,95 МБ | только запекание |
| `windows` | 2585 × `[quad, rgb, layer, district]` | 0,30 МБ | запекание + sim (здание, центр) |
| `optional` | 3748 × `[quad, rgb, layer, district, key]` (= `live-data.wins` 2703 + `kwins` 1045) | 0,43 МБ | то же |
| `ads` | 11 × `[quad, layer]` | — | запекание |
| `maxLayer` | 19165 | — | sim (`depth`) |
| `land` | 10 контуров (58–1104 точек) | 34 КБ | запекание; сглаженные контуры — sim (`api.shore`, фейерверки над водой) |
| `roads` | 308 × `{class, street, points}` | 68 КБ | запекание; sim берёт уже скруглённые `api.roadPaths` (165) и `api.streetPaths` (308) |
| `trees` | 5249 × `[x,y,r]` | 0,24 МБ | только запекание |
| `projection` | `{ox, oy, g, center}` | — | sim |
| `sq, hero` | точки | — | голограмма, sim |
| `pads` | 1156 × `[x,y,d,kind,h,[gx,gy],kid]` | 57 КБ | sim (владелец, площадки-якоря) |
| `owners` | `{layer: buildingId}`, 19 065 | 0,27 МБ | запекание + sim (как массив по слою) |
| `buildings` | 3937 × `{id, kind, ground, surfaces:[{kind:wall|roof, points[4], layer}]}` | 1,89 МБ | sim (полёты, стены, хабы, подъём) |
| `prototypeRoofs`, `prototypePads` | 1249, 1156 (= `live-data.roofs`, `.pads`) | 0,17 МБ | sim (слоты S/M/D) |
| `signLayers` | 82 | — | sim (вывески не тонируются) |
| `equipment` | 1449 | 0,88 МБ | **не используется рендером** |
| `landingPads` | 58 | 12 КБ | **не используется** (слоты считаются заново) |
| `sources` | хеши источников | — | метаданные |

`live-data.json` (0,38 МБ): `names` (9 районов), `tints`, `pads`, `roofs`, `wins`, `kwins`, `roads`, `ads`, `signs`,
`ants`, `boats`; GPU-live использует `names, tints, pads, roofs, wins, kwins` и подменяет `roads` на `gpu.roadPaths`.
`growth-plots.json` (0,94 МБ): 3889 участков `{id, building, ground, footprint}` — связь участков `/city` со зданиями.
`assets/live/config.json`: `halfLifeSeconds 480, eventGain .38, zeroThreshold .001, systemTags, maxFlights 9`.

### 2.2 Рекомендация: запекание при сборке

**Рекомендую:** `viz/saver/metal/bake.mjs` при сборке запускает настоящий `main.js` под записывающей заглушкой WebGL2
(подход проверен зондом) и пишет два файла в `Contents/Resources`:

- `city.bin` — GPU-буферы байт-в-байт как в браузере + потоки подъёма зданий (§3.6). Загрузка: `Data(contentsOf:,
  options:.alwaysMapped)` → `makeBuffer(bytes:length:options:.storageModeShared)`, ~5 мс на 21 МБ.
- `sim.json` — только то, что нужно симуляции (здания, площадки, крыши, слоты, пути улиц, берег, участки, метаданные
  окон, `owners` массивом, имена/цвета районов, `roofFaces` как `[cx, cy, layer]` — по ним `roofDepth` (`main.js:276`)
  даёт глубину площадок, змеек, посадок и колец); `commands`, `trees`, `equipment`, `landingPads` не входят.
  Ожидаемо ~3,5 МБ, `JSONDecoder` вне главного потока. *ponytail: если декодирование дольше 300 мс на M5 Pro —
  перевести эти таблицы тоже в бинарные секции `city.bin`.*
  Версии `sim.json` (`bake.mjs VERSION`, `SimData.version`; другая версия не загружается): 1 — S2; 2 — ключ `ads`
  (11 рекламных квадратов `scene.json`, по ним `district-work.js` исключает окна фасадов; S7). `city.bin` в S7 не менялся.

Почему так, а не иначе:

| Вариант | Цена | Решение |
|---|---|---|
| Swift читает `scene.json` и строит геометрию сам (порт earcut, скруглений, лент, отражений, береговых огней) | ~800 строк Swift, расхождение с web при каждой правке `main.js`, разбор 5,7 МБ JSON при каждом старте | отклонено |
| Запечённый блоб закоммитить в git | 21 МБ бинарника на каждое обновление города | отклонено |
| **Запекание при сборке настоящим `main.js`** | `node ≥ 18` становится зависимостью сборки saver | **рекомендовано** |

Формат `city.bin`: заголовок `"DLMC"`, версия (2), число секций, SHA-256 входов (`scene.json`, `growth-plots.json`,
`live-data.json`, `main.js`, `growth.js`, `vendor/earcut.js`, `hologram.js` — добавлен в версии 2 по ревью S2, F1); таблица секций `{name[16], offset u64, length u64,
stride u32, count u32}`; секции выровнены на 16 байт, little-endian:

| Секция | Stride | Содержимое |
|---|---|---|
| `terrain`, `city` | 24 | pos3 col3 (как `mesh()` в `main.js`) |
| `cityLift` | 8 | `u16 building` (0xFFFF — нет), `u16 pad`, `f32 liftBase` на вершину `city` |
| `roads` | 36 | pos3 col3 roadId1 centre2 |
| `reflect` | 40 | pos3 local2 col3 detail2 |
| `fog` | 32 | pos3 local2 col3 |
| `winQuad` | 8 | 6 вершин единичного квада |
| `winInst` / `winState0` / `winTiming` | 28 / 16 / 12 | как в браузере; `winState0` = начальное `stateData` (`live.baseState`) |
| `winLift` | 16 | `u16 building`, `u16 pad`, `f32 base0, base1, base3` (углы q0, q1, q3) |
| `ads` | 20 | 11 × 6 вершин pos3 uv2 + `adMeta` (tall, индекс) |

Запекание сопоставляет буферы по формату атрибутов (stride, число атрибутов) и порядку создания и **падает с понятной
ошибкой**, если формат в `main.js` изменился. Соответствие вершин `city` командам проверяется подсчётом: квад даёт
6 вершин, 12-угольник 30, линия — 6 на сегмент после фильтра дублей; сумма обязана равняться 100 752.

### 2.3 Сервер: что берёт рендерер

| Источник | Поля | Во что превращается |
|---|---|---|
| `GET /state` (опрос) и SSE `event: state` | `machine`; `stages[]{name, repo, open, goal, hub{title, ctx}, workers[]{role, engine, model, working, title}, questions}`; `limits`; `celebrations[]{id, kind, project, ts}` | открытый хаб = здание проекта с огнями (`hubs.js`), `ctx` → высота хаба, `questions>0` → золотой маяк и вывеска; работник = такси (`engine` → вид спрайта, `model` → размер, `working` → патруль и уровень `district-work`, исчез → улетает); `celebrations` → фейерверк (что было при загрузке, не повторяется); `limits` в live-режиме видны только в подсказке над башней владельца (`tipLines`) — в saver не нужны |
| SSE `event: line` | `stage, repo, tag, text, at, from[stage,role], engine, to[[stage,role]]` | тепло района (`zone` проекта стадии, иначе `wastes`); тепло хаба; тревоги (`QUESTION`/`BLOCKED`/упавший `EXIT`, снимаются ответом); камера летит к автору (`focus`, z=2,1 на 7 с); рейс такси от автора к адресату (`@owner` → башня владельца, `@hub X` → хаб, роль → её такси); строка тикера. `pace`/`watchdog` не греют |
| `GET /city` (старт, раз в 60 с, при новой стадии) | `date`; `projects[]{id, stages, tagPrefixes, zone, tower, mainPlot{id, X, Y, h, …}, colour, plots, light, closed, area}`; `plotOwners[]{id, owner, dark, level, reserved}` | стадия → проект (`cityProject`, включая особый случай `codex-backlog-20261023` с `tagPrefixes`); место хаба (`tower` → площадка `live-data.pads`, иначе `mainPlot`); территория такси (слоты на своих участках); подъём зданий по `level`; участки фейерверка и `district-work`; цвет проекта через `displayColour` |
| `GET /history?hours=168` | `lines[Event]` | прогрев тепла, восстановление открытых тревог, тепло хабов |

`aggressiveCaptures`, `baseDistricts` и прочее `/city` нужны только «Районам».
Старый `Feed.swift` уже читает `/state` (опрос 5 с), SSE и `/history`; его `State` не знает `celebrations` — добавить
необязательное поле (старый saver не заметит).

### 2.4 Цепочка «строка журнала → картинка» (`aquarium.js event` → `runtime.js dispatch`)

1. `model.ingest(district)`; `bumpHub`; `alerts.track` (голограмма над хабом, восстановление из истории).
2. `resolve(from)` → кабина или хаб автора, `pulse=1`, `focus(world)` (если `follow`).
3. `aq.dispatch`: адресат (`addressee`) → задание; при свободном лимите (9 рейсов всего, 3 на проект) берётся такси
   проекта, иначе очередь (24, владелец первым, 30 с) или искра + каскад окон.
4. Полёт: `slotFor` (размер такси ↔ тип площадки S/M/D, половины D), `flight.plan`, подъём → крейсер → зависание 0,9 с →
   спуск. На спуске конус света вниз.
5. `arrive`: `beam` (свет на стены получателя и соседей, импульс вверх по окнам), `landing` (вспышка 1,4 с), `bolt`
   (змейки по крышам), `spark` (каскад окон района), тепло района, обратный рейс домой.

---

## 3. Архитектура Metal

### 3.1 Объекты и потоки

```
DelamainLiveView : ScreenSaverView          (новый главный класс; по одному на view хоста)
 ├─ режим .metal  → CityRenderer (на view): CAMetalLayer, MSAA/glow-цели, камера, кадр, HUDLayer поверх
 └─ режим .legacy → DelamainSaverView (старый, как дочерний view; его startAnimation/stopAnimation зовём сами)

CityRuntime.shared                           (один на процесс)
 ├─ MTLDevice, MTLCommandQueue, pipeline/depth states, статические буферы из city.bin, текстуры
 ├─ Feed (один SSE на процесс) → LiveState (стадии, хабы, кабины, проекты, тепло, тревоги)
 ├─ Sim: Aquarium, Celebrations, DistrictWork, Hubs, Windows — шаг 1/60 с
 └─ SimFrame: вершины painter + батчи, состояние окон, traffic[308], lift[3937], подписи
```

- Часы: каждый view держит `NSView.displayLink` (macOS 14+, как старый saver) с
  `preferredFrameRateRange = 30…30`; запасной путь — `animateOneFrame` при `animationTimeInterval = 1/30`.
- Первый view, чей тик пришёл, догоняет симуляцию фиксированными шагами по 1/60 с (не более 6 за тик) и строит один
  `SimFrame`; остальные view в этом интервале берут готовый. **Почему 1/60:** шлейфы набирают точку раз в >16 мс
  (`runtime.js stepFlyers`), каскад окон — `26·dt`, EMA трафика; при шаге 1/30 шлейфы стали бы вдвое реже и длиннее
  по времени, а детерминизм ГСЧ разошёлся бы с web.
- Painter заполняет два Swift-массива один раз — мягкий поток (для glow) и резкий (для основного прохода), у каждого
  свой список батчей. Каждый view при кодировании копирует в **свой слот кольца всё, что меняется за кадр**: оба потока
  painter, состояние окон (101 КБ), `traffic[308]`, `lift[3937]`, uniforms. 3 слота (`storageModeShared`, ≈ 8,6 МБ)
  и семафор на 3: CPU не трогает слот, пока GPU его читает. Копия ≤ 0,5 мс и снимает межвидовую синхронизацию.
- Время: одна шкала «мс от старта `CityRuntime`» вместо `performance.now` (в шейдер — `Float` секунд от старта, как
  `t/1000` в web от загрузки страницы); `nowMs()` из `Feed.swift` считает от включения системы и при аптайме в
  неделю теряет во `float32` шаг до 0,06–0,13 с — отражения и голограмма дёргались бы.
- Рисуют только view с `running && window != nil && window.occlusionState.contains(.visible) && bounds > 0`; у
  остальных `nextDrawable()` не вызывается (иначе ожидание до 1 с на главном потоке хоста). `allowsNextDrawableTimeout`
  включён, время ожидания drawable идёт в диагностику. Симуляция живёт, пока работает хотя бы один view.

### 3.2 Граф проходов Metal (на видимый view, на кадр)

| # | Проход | Цель | Load / Store | Содержимое |
|---|---|---|---|---|
| 0 | загрузка | — | — | слот кольца: оба потока painter, `state[6333]`, `traffic[308]`, `lift[3937]`, uniforms |
| 1 | glow | `glowTex` 960×540 `rgba8Unorm`, глубина `depth16Unorm` memoryless, 1× | clear (0,0,0,1)/1 → store / dontCare | terrain, reflections, roads, city, windows, ads, hologram, мягкий поток painter, fog |
| 2 | blurH узкий | `tempTex` | dontCare → store | blur(glowTex, 2/960, 0) |
| 3 | blurV узкий | `glowTex` | dontCare → store | blur(tempTex, 0, 2/540) |
| 4 | blurH широкий | `wideTex` | dontCare → store | blur(glowTex, 10/960, 0) |
| 5 | blurV широкий | `tempTex` | dontCare → store | blur(wideTex, 0, 10/540) |
| 6 | основной | MSAA 4× `bgra8Unorm` memoryless + `depth32Float` memoryless → resolve в drawable | clear → multisampleResolve | ground, terrain, reflections, roads, city, windows, ads, hologram, резкий поток painter, combine(glowTex), combine(tempTex) |
| 7 | (диагностика) | blit drawable → `MTLBuffer` | — | один кадр в PNG (§3.9) |

Состояния: глубина `lessEqual`+запись; `lessEqual` без записи (отражения, голограмма, painter); без глубины (ground,
fog, combine, blur). Смешивание: нет; `one/one`; `sourceAlpha/one`; `sourceAlpha/oneMinusSourceAlpha` (альфа так же).
Ключ pipeline = (функции, формат цвета, формат глубины, `sampleCount`, смешивание): glow — `rgba8Unorm`/`depth16Unorm`/1,
основной — `bgra8Unorm`/`depth32Float`/4, blur — `rgba8Unorm`/нет/1. Батчи painter без текстуры (в web `null`)
получают белую текстуру 1×1: шейдер с `texture2d` требует привязки.

### 3.3 Вершинные форматы

Буферы `city.bin` подаются без перепаковки (`MTLVertexDescriptor` с теми же offset/stride), поток подъёма — отдельный
буфер, чтобы основные данные оставались байт-в-байт как в браузере и сравнивались хешем.

| Pipeline | buffer 0 | buffer 1+ |
|---|---|---|
| solid (terrain) | pos3@0, col3@12 / 24 | — |
| solid (city) | то же | `cityLift` по `vertex_id`, `lift[3937]` |
| road | pos3@0, col3@12, roadId@24, centre2@28 / 36 | `traffic[308]` (constant) |
| reflection | pos3@0, local2@12, col3@20, detail2@32 / 40 | — |
| fog | pos3@0, local2@12, col3@20 / 32 | — |
| window | `winQuad` uv2 (на вершину) | `winInst` (28), `state` (16), `winTiming` (12), `winLift` (16) по `instance_id`; `lift[]` |
| ad | pos3@0, uv2@12 / 20 | текстура кадра |
| painter | pos3@0, rgba4@12, uv2@28, mode@36 / 40 | текстура батча |
| hologram, blur, combine, ground | без буферов, `vertex_id` | — |

### 3.4 MSL: эквиваленты

Общий файл `Common.metal`. Каждый остальной `.metal` (`Static`, `Painter`, `Probe`) компилируется **отдельной**
библиотекой с `Common.metal` в начале: файлы пишут разные срезы, совпадение имён (`VOut`) или ошибка в одном не
должны ронять остальные; вершинная и фрагментная функции pipeline могут быть из разных библиотек.

```metal
#include <metal_stdlib>
using namespace metal;

struct ViewU { float4 camera; float time; float emission; float terrainFade; float impulse; };

// GL клип z ∈ [-1,1] → Metal [0,1]; порядок глубины тот же, смещения вида -0.000002 сохраняются.
inline float4 project(float3 p, float4 camera) {
  float2 xy = (p.xy - camera.xy) * camera.zw * float2(2.0, -2.0) + float2(-1.0, 1.0);
  return float4(xy, p.z * 0.5 + 0.5, 1.0);
}
// GLSL-семантика там, где MSL отличается или не определён:
inline float gl_mod(float x, float y) { return x - y * floor(x / y); }            // fmod усекает к нулю
inline float gl_smoothstep(float e0, float e1, float x) {                            // e0 > e1 в fog и режимах 8/10
  float t = clamp((x - e0) / (e1 - e0), 0.0, 1.0); return t * t * (3.0 - 2.0 * t);
}
```

`solid`:

```metal
struct SolidIn { float3 position [[attribute(0)]]; float3 color [[attribute(1)]]; };
struct Lift { ushort building; ushort pad; float base; };
struct VOut { float4 position [[position]]; float3 col; float2 world; };

vertex VOut city_vs(SolidIn in [[stage_in]], uint vid [[vertex_id]], constant ViewU& v [[buffer(1)]],
                    const device Lift* lifts [[buffer(2)]], const device float* lift [[buffer(3)]]) {
  float3 p = in.position; Lift L = lifts[vid];
  if (L.building != 0xFFFF) p.y -= L.base * lift[L.building];            // growth.point, §3.6
  return { project(p, v.camera), in.color, p.xy };
}
fragment float4 solid_fs(VOut in [[stage_in]], constant ViewU& v [[buffer(0)]]) {
  float3 c = in.col; float2 w = in.world;
  float a = w.x / 0.75 - 1156.61286238, b = 2.0 * ((w.y + 40.0) / 0.75 - 651.59560046);
  float2 src = float2(1000.0, 562.5) + float2x2(float2(.795191, .606359), float2(-.606359, .795191)) * (float2(a + b, b - a) * 0.5);
  float edge = gl_smoothstep(0.0, 70.0, min(min(src.x, 2000.0 - src.x), min(src.y, 1125.0 - src.y)));
  float2 d = (w - float2(900, 300)) / float2(830, 400);
  float3 sky = (float3(6, 6, 16) + exp(-dot(d, d)) * float3(16, 6, 30)) / 255.0;
  c = mix(sky, c, mix(1.0, edge, v.terrainFade));
  c *= clamp(1.06 - pow(length((w - float2(900, 350)) / float2(1188, 594)), 3.0) * 0.6, 0.3, 1.0);
  if (v.emission > 0.0) c *= gl_smoothstep(.15, .55, max(c.r, max(c.g, c.b)));
  return float4(c, 1.0);
}
```

`mat2` в GLSL и `float2x2(col0, col1)` в MSL оба по столбцам — порядок аргументов совпадает.

Окна:

```metal
struct WinInst { packed_float3 origin; packed_float4 axes; };                       // 28 B
struct WinLift { ushort building; ushort pad; float b0, b1, b3; };                  // 16 B
vertex VOut win_vs(uint vid [[vertex_id]], uint iid [[instance_id]],
    const device float2* quad [[buffer(0)]], const device WinInst* inst [[buffer(1)]],
    const device float4* state [[buffer(2)]], const device packed_float3* timing [[buffer(3)]],
    const device WinLift* wl [[buffer(4)]], const device float* lift [[buffer(5)]], constant ViewU& v [[buffer(6)]]) {
  float2 uv = quad[vid]; WinInst w = inst[iid]; WinLift L = wl[iid];
  float k = L.building == 0xFFFF ? 0.0 : lift[L.building];
  float2 o  = float2(w.origin.xy) - float2(0, L.b0 * k);
  float2 ax = float2(w.axes.xy)   - float2(0, (L.b1 - L.b0) * k);
  float2 ay = float2(w.axes.zw)   - float2(0, (L.b3 - L.b0) * k);
  float2 p = o + uv.x * ax + uv.y * ay;
  float4 s = state[iid]; float3 t = float3(timing[iid]); float life = s.a;
  if (life < 0.0) life = step(gl_mod(v.time + t.x, 13.0), 0.16) * t.y;
  if (v.impulse >= 0.0 && t.z < 0.5) { float age = v.time - v.impulse - t.x * .025; life = max(life, step(0.0, age) * step(age, .42)); }
  VOut o2 = { project(float3(p, w.origin.z), v.camera), s.rgb * max(0.0, life), p };
  if (life <= 0.0) o2.position = float4(3, 3, 3, 1);
  return o2;
}
```

Painter (фрагмент; режимы 3, 6, 12 не переносятся):

```metal
struct PIn { float3 position [[attribute(0)]]; float4 color [[attribute(1)]]; float2 local [[attribute(2)]]; float mode [[attribute(3)]]; };
struct POut { float4 position [[position]]; float4 col; float2 uv; float mode [[flat]]; };
fragment float4 painter_fs(POut in [[stage_in]], texture2d<float> art [[texture(0)]], sampler s [[sampler(0)]]) {
  float4 c = in.col; float2 uv = in.uv; float m = in.mode;
  if (m == 1.0) { float r = length(uv); c.a *= pow(max(0.0, 1.0 - r), 2.0); }
  if (m == 2.0) c.a *= clamp(1.0 - uv.y, 0.0, 1.0);
  if (m == 4.0) c *= art.sample(s, uv);
  if (m == 5.0) c.a *= pow(clamp(uv.y, 0.0, 1.0), 1.7);
  if (m == 7.0) { float r = length(uv); c.a *= 1.0 - smoothstep(1.0 - fwidth(r), 1.0, r); }
  if (m == 8.0) c.a *= exp(-uv.y * uv.y * 3.0) * gl_smoothstep(1.0, 0.8, abs(uv.y));
  if (m == 10.0) c.a *= exp(-dot(uv, uv) * 3.0) * gl_smoothstep(1.0, 0.8, length(uv));
  if (m == 9.0) c.a *= 1.0 - smoothstep(1.0 - max(fwidth(uv.y), 0.05), 1.0, abs(uv.y));
  if (c.a < 0.002) discard_fragment();
  return c;
}
```

Полноэкранные проходы (`ground`, `blur`, `combine`): `uv` держать в соглашении GL (y вверх), а текстуры читать по
`float2(uv.x, 1 - uv.y)` — иначе glow перевернётся (в Metal строка 0 текстуры сверху). Дизеринг `combine` берёт
`[[position]]` с началом сверху: шум ±0,5/255 переворачивается — на результат не влияет, отмечено для чистоты сравнения.

```metal
fragment float4 blur_fs(FOut in [[stage_in]], texture2d<float> art [[texture(0)]], sampler s [[sampler(0)]],
                        constant float2& dir [[buffer(0)]]) {
  float2 uv = float2(in.uv.x, 1.0 - in.uv.y);
  float3 c = art.sample(s, uv).rgb * .227027;
  c += (art.sample(s, uv + dir * 1.384615).rgb + art.sample(s, uv - dir * 1.384615).rgb) * .316216;
  c += (art.sample(s, uv + dir * 3.230769).rgb + art.sample(s, uv - dir * 3.230769).rgb) * .070270;
  return float4(c, 1.0);
}
```

Отражения, туман, реклама, голограмма, ground, combine переносятся построчно (§1.4).

### 3.5 Правила паритета цвета и точности

Город «тот же» решается здесь, а не в геометрии:

1. Кадр `bgra8Unorm` (не `_srgb`), `CAMetalLayer.colorspace = sRGB`: WebGL смешивает в закодированных значениях, без
   линеаризации. Текстуры `rgba8Unorm` (не `_srgb`).
2. Текстуры без премультипликации, как WebGL по умолчанию. `MTKTextureLoader` и `CGBitmapContext` для этого не годятся
   (контекст RGBA8 без премультипликации не создаётся, а обратное деление портит края спрайтов такси):
   `vImageBuffer_InitWithCGImage` с форматом `RGBA8888`, альфа `.last` (Accelerate), либо сырые байты
   `CGImage.dataProvider`, если декодер уже отдал `.last`. Проверка — тексель на краю спрайта такси против PNG.
   `holo.png` (RGB, ICC sRGB — браузер оставляет значения как есть) расширить до RGBA с A=255.
3. MSAA 4× в основном проходе (как `antialias:true` в Chrome); glow без MSAA и с `depth16Unorm` — у web там
   `DEPTH_COMPONENT16`, его грубость (смещения 2·10⁻⁶ неразличимы) — часть картинки.
4. Компиляция MSL без fast-math (`MTLCompileOptions.mathMode = .safe` на macOS 15+, иначе `fastMathEnabled = false`);
   оставить, если сравнение пикселей (S2) не покажет иного.
5. `gl_mod`, `gl_smoothstep` (обратные края), переворот uv — §3.4.
6. Painter: вершины в float32, как `Float32Array` в web; CPU-математика в `Double`, как JS.

### 3.6 Предрасчёт на CPU и подъём зданий

- earcut **не портируется**: город и terrain запекаются, painter триангулирует веером.
- Подъём здания линеен по коэффициенту: `liftPoint(b, p, lift)` = `p.y − base(p)·lift`, где `base` — расстояние до линии
  земли для точки на стене или высота стены для крыши и оборудования. `bake.mjs` вычисляет `base` для каждой вершины
  `city` и для углов q0/q1/q3 каждого окна, вызывая настоящий `growth.liftPoint`. GPU применяет
  `lift[building]`, который симуляция пересчитывает так же, как `growth.point`:
  `hubScale(id)` задан → `k−1` (при `k=1` — 0, уровень участка игнорируется); иначе участок проекта, не зарезервирован,
  здание не стоит на площадке (`fixed`) → `clamp(level,0,3)·0.09`; иначе 0.
  Итог: ни пересборки меша города, ни `hubMesh` — рост хаба стоит одну запись в `lift[]` за кадр.
- Отклонение: 139 линий (`'l'`) в web утолщаются после подъёма, в запечённом варианте — до. Касается только поднятых
  зданий, разница в доли единицы. *ponytail: перестраивать линии поднятого здания на CPU, если сравнение покажет.*
- На CPU в Swift остаются (как в web): огни хабов, стены прибытия (`createArrivalWalls` по `hubShape`), препятствия
  полёта (`raiseClearance`), фасады фейерверков и `district-work` — всё через `liftPoint`.

### 3.7 Порт симуляции

**Рекомендую порт на Swift, модуль в модуль**, с тестами паритета в Node. Это продолжение уже принятого в репозитории
приёма: `CityModel.swift` портирует генератор `viz.html` значение в значение, `saver/tests/check-parity.mjs` сверяет
в V8 и Swift.

| JS | Swift | ~строк |
|---|---|---|
| `painter.js` | `Painter.swift` | 450 |
| `runtime.js` (без demo/response) | `Aquarium.swift` | 1800 |
| `flight.js`, `lighting.js` | `Flight.swift`, `Lighting.swift` | 450 |
| `hubs.js`, `growth.js` (point/lift/displayColour), `main.js hubHeights` | `Hubs.swift`, `Growth.swift` | 500 |
| `live.js` (окна, хабы, камера), `viz.html` (состояние, `focus/moveCamera`, `cityProject`), `render.js LiveCity`, `aquarium.js AquariumLiveCity`, `model.js`, `alerts.js` | `LiveState.swift`, `Windows.swift`, `Camera.swift` | 1000 |
| `celebrations.js`, `district-work.js` | `Celebrations.swift`, `DistrictWork.swift` | 900 |

Правила детерминизма: `Mulberry`, `jsHash` и `jsHypot` (повтор `Math.hypot` из V8) уже есть в `CityModel.swift`;
везде, где JS зовёт `Math.hypot`, — `jsHypot`. Тот же порядок вызовов `live.rand()` (`mulberry(14814)`), `rng(seed)`
из celebrations/district-work, `fxSeed=7` посадок; время — шкала «мс от старта `CityRuntime`» (§3.1) для
`performance.now` и `Date` для журнала; `reduce motion` = `NSWorkspace.shared.accessibilityDisplayShouldReduceMotion`
во всех местах, где web спрашивает `matchMedia`. sin/cos/pow/exp в V8 и libm macOS не обязаны совпадать до бита,
поэтому паритет сравнивается с допуском, а не хешем (§5.1).
Каждый Swift-файл в шапке хранит SHA-256 своего JS-источника (`// PORTED_FROM viz/assets/gl/runtime.js sha256:…`);
тест паритета сообщает, если JS ушёл вперёд — так видно, что порт отстал, а сборка не ломается.

Отклонённая альтернатива — JavaScriptCore с исходными модулями:
- `runtime.js` опирается на глобали `viz.html` (`machines, cabs, towers, cityProject, cam, W, H, P, unit, LANG…`),
  а сама страница — 1464 строки, связанные с DOM; пришлось бы переделывать web-страницу (чужие ветки, конфликты);
- JIT в `legacyScreenSaver` не гарантирован (нужен entitlement хоста); без JIT тесселяция painter (до 210 тыс. вершин
  за кадр) в интерпретаторе, вероятно, не уложится в бюджет; это не проверялось.
Пересмотреть, если web-город продолжит меняться еженедельно быстрее, чем порт успевает: цена порта растёт с каждой
правкой web.

### 3.8 Текст, HUD, ростер, подписи

- Metal рисует только город. Тексты — `CATextLayer`/`CALayer` (Core Text, как canvas-текст в браузере) в `HUDLayer`
  над `CAMetalLayer`:
  - экранные: бренд, строка машин, LIVE/REPLAY, легенда, ростер, тикер — порт `viz.html hud()/renderRoster()/tick()`;
    образец того же на CA — `DelamainSaver.swift hud()/roster()/layoutTicker()` и `TextL` (тот же модуль, можно брать);
  - привязанные к миру: названия районов, неоновые вывески хабов (тень = `shadowColor/shadowRadius`), табличка
    владельца — переставляются каждый кадр по камере: `screen = (scene − view.xy) · s`, `s = max(W/1800, H/780)·z`.
- Синхронность: `CAMetalLayer.presentsWithTransaction = true`; в одной `CATransaction` — обновить позиции подписей,
  `commit` буфера команд, `waitUntilScheduled`, `drawable.present()`. Иначе подписи отстают от зданий на кадр, когда
  камера летит к событию.
- Чтение кадра: `CALayer.render(in:)` (как пишет PNG старый saver) **не видит содержимое `CAMetalLayer`**.
  В режиме диагностики: `framebufferOnly = false`, blit drawable → общий `MTLBuffer`, в обработчике завершения —
  `CGImage` (BGRA), поверх `hudLayer.render(in:)`, PNG в `NSTemporaryDirectory()` (в контейнере хоста) и ping
  `/state?saver=metal&frame=written&path=…`, как сейчас.
- *ponytail: атлас глифов Core Text → текстура → Metal, если CA-оверлей окажется несинхронным или дорогим.*

### 3.9 Жизненный цикл в `legacyScreenSaver`, два view, запасной режим

- Хост делает два полноэкранных view на процесс, и оба анимируются (README saver); на Sonoma+ при каждом старте создаётся
  новый view, а старый не уничтожается, `stopAnimation` может не прийти. Сохранить приёмы старого saver: остановка по
  `com.apple.screensaver.willstop`, `viewDidMoveToWindow(nil)` → `halt()`, `IOPMAssertion` против сна дисплея только
  пока идёт показ. Добавить: не кодировать кадры для невидимого view; освобождать drawable и кольцо при `halt`.
- Переключатель режима — новый ключ `renderer` в `dev.delamain.saver`: `legacy` (по умолчанию до S8) / `metal`.
  В режиме `metal` запасной `legacy` включается, если нет Metal-устройства, не собрались шейдеры, нет `city.bin`/`sim.json`,
  или сервер не ответил на `/state` 15 с; при пропаже сервера >60 с — снова `legacy`, при возврате — `metal`.
  Пороги — предложение (§6). Пока ресурсы грузятся и первый `/state` не пришёл, Metal-слой показывает градиент неба
  (`ground`) и строку «подключаюсь…» в HUD, а не старый город: иначе каждый запуск начинался бы с мелькания другого
  стиля, и два Feed работали бы одновременно. `legacy` — только при настоящем отказе.
- Feed: в режиме `metal` один на процесс (`CityRuntime`); старый view в режиме `legacy` держит свой (как сейчас);
  одновременно они не работают.
- Диагностика (ключ `diagnostics`): к опросу `/state` добавить `renderer, fps, cpu_ms (симуляция+painter), gpu_ms
  (gpuEndTime−gpuStartTime), verts, views_visible, drawable WxH, occl`.

### 3.10 Файлы

```
viz/saver/
  DelamainSaver.swift, CityModel.swift, CityRender.swift, Strings.swift   старый saver (fallback), не трогать, кроме
                                                                         @objc-имени (S1)
  Feed.swift                    + необязательное State.celebrations, /history?hours=168 (S4)
  Info.plist                    NSPrincipalClass → DelamainLiveView (S1)
  METAL-PORT.md                 этот документ
  metal/
    bake.mjs                    запекание city.bin + sim.json (S2)
    stub-webgl.mjs              записывающая заглушка WebGL2 + загрузчик JS-модулей в vm; её используют bake.mjs и все
                                тесты паритета (S2, первым коммитом)
    LiveView.swift              DelamainLiveView: жизненный цикл, режимы, часы, диагностика, дамп кадра (S1)
    Contracts.swift             общие протоколы и типы (S1, заморожены): PainterAPI, SimModule, SimFrame, LiveWorld и
                                точки расширения, которые уже вызывают LiveView/Renderer/metal-frame —
                                HUDProvider (подписи и панели), PainterPass (два потока painter в проходах),
                                FrameScenario (сценарий кадра для metal-frame); срез добавляет реализацию своим файлом,
                                чужие файлы не правит
    Runtime.swift               CityRuntime: устройство, pipelines, загрузка ресурсов, шаг симуляции (S1 каркас, S8)
    Renderer.swift              CityRenderer: CAMetalLayer, цели, граф проходов (S1 каркас, S2)
    SceneData.swift             чтение city.bin и sim.json (S2)
    Common.metal                перенос, gl_mod, gl_smoothstep, общие структуры (S1)
    Static.metal                solid/road/win/ad/reflection/fog/ground/hologram/blur/combine (S2)
    Painter.swift, Painter.metal                                                          (S3)
    LiveState.swift, Camera.swift, Windows.swift, HUD.swift                               (S4)
    Aquarium.swift, Flight.swift, Lighting.swift                                          (S5)
    Hubs.swift, Growth.swift                                                              (S6)
    Celebrations.swift, DistrictWork.swift                                                (S7)
    tests/                      у каждого среза свои файлы с префиксом; общие — только для чтения
      s2-bake-check.mjs         структура и хеши city.bin
      metal-frame.swift         CLI: city.bin + шейдеры + FrameScenario → PNG при заданных камере и времени, без хоста (S2)
      s2-ref.html, s2-capture-ref.cjs   эталон WebGL: main.js с auto:false, рендер в момент T, чтение пикселей (S2)
      compare.py                метрики + контактный лист (S2)
      fixtures/                 записанные /state, /city, /history?hours=168 и сценарий строк журнала (S4, первым коммитом)
      s3-painter-parity.mjs, s3-scenario.swift                         (S3)
      s4-state-parity.mjs, s4-dump.swift                               (S4)
      s5-sim-parity.mjs, s5-dump.swift, s5-scenario.swift              (S5)
      s6-…, s7-…                                                       (S6, S7 так же)
      live-ref.cjs              детерминированные кадры live-страницы по образцу viz/tests/gl/default-parity.cjs (S8)
```

### 3.11 Сборка (`viz/build.sh`, без Xcode-проекта)

- `node saver/metal/bake.mjs assets/gl "$saver/Contents/Resources"` — до `swiftc`; при отсутствии `node` сборка падает
  с понятным сообщением (новая зависимость, отметить в README).
- `swiftc … saver/*.swift saver/metal/*.swift` + `-framework Metal -framework QuartzCore` (Metal добавить).
- `cp saver/metal/*.metal`, `assets/gl/art/*.png`, `assets/holo.png` в `Resources`.
- **Шейдеры компилируются при запуске**: `device.makeLibrary(source:options:)`, по библиотеке на файл с `Common.metal`
  в начале (§3.4). Почему не
  `xcrun metal`/`metallib` при сборке: на этой машине `metal` — отдельно загружаемый Metal Toolchain (cryptex
  MobileAsset), у Command Line Tools его может не быть; компиляция при запуске стоит ~0,1–0,3 с один раз на процесс и
  кешируется системой; ошибка компиляции → режим `legacy` + строка в диагностике. Проверка без хоста — `metal-frame`
  (тот же путь компиляции). В песочнице хоста это проверяет S1.
- Цель остаётся `macos13`; `NSView.displayLink` под `#available(macOS 14)`, как сейчас. API Metal 4 (`MTL4…`) не нужны.

### 3.12 Бюджет: 3456×2234, 30 кадров/с, два view

| Статья | Цель | Основание |
|---|---|---|
| GPU на видимый view | ≤ 6 мс/кадр | ~252 тыс. статических треугольников × 2 прохода (glow 0,5 Мп, основной 7,7 Мп), painter ≤ 210 тыс. вершин, MSAA на тайловой памяти (memoryless) |
| CPU симуляция (2 шага по 1/60) + painter | ≤ 4 мс/кадр | те же алгоритмы, что в V8; тесселяция без аллокаций, запись прямо в массив |
| CPU кодирование и загрузка, на view | ≤ 1 мс | ≤ 8,6 МБ memcpy; 42 статических вызова + единицы батчей двух потоков painter (не сотни, как в web, §1.5) |
| Процесс в среднем | ≤ 15 % одного ядра при одном видимом view, ≤ 25 % при двух | против ~95 % у WKWebView с rAF-шимом |
| Память GPU | статика 21,3 МБ; drawable 3 × 30,9 МБ на видимый view; glow 3 × 2,1 МБ; MSAA memoryless | ≈ 120 МБ на видимый view |
| Старт до первого кадра города | ≤ 1,5 с (MSL ≤ 0,3 с, `city.bin` ≤ 0,05 с, `sim.json` ≤ 0,3 с вне главного потока) | пока не готово — небо и «подключаюсь…» (§3.9) |
| Ритм | 30 кадров/с, p95 интервала ≤ 40 мс | ProMotion: рывки Metal при 60 fps в полноэкранном режиме известны (Apple Developer Forums 733033) — проверить 30 в S1 |

Цифры — цели для проверки, а не замеры: S1 калибрует их синтетикой в хосте, S8 подтверждает на реальном городе.

---

## 4. План срезов

### 4.1 Порядок и зависимости

```
S1 хост + каркас + Contracts ─┬─ S2 запекание, stub-webgl, статический город, metal-frame ─┬─ S3 painter ─┐
                              └─ S4 состояние, Feed, камера, HUD, fixtures ────────────────┤             │
            код S5, S6, S7 — параллельно после первых коммитов S2 (stub, sim.json) и S4 (fixtures);  │
            их визуальные DoD — только после слияния S2 + S3 + S4 ────────────────────────────────┴─ S8
```

- S1 — ворота: если `CAMetalLayer` в хосте не виден на экране, остальное не начинается, вопрос возвращается владельцу.
- Первые коммиты, которых ждут другие: S1 — `Contracts.swift`; S2 — `stub-webgl.mjs` и типы `sim.json`;
  S4 — `tests/fixtures/` и `LiveWorld` в реализации.
- S5 использует `hubShape` (масштаб хаба для стен прибытия) из S6: до слияния S6 — тождественная заглушка.
- Пороги пиксельного сравнения (§5.3) зафиксированы этим документом до начала S2; ослабить их может только ревьюер
  или владелец, с записью причины.

### 4.2 Срезы

**S1. Проверка хоста и каркас.** Файлы: `metal/LiveView.swift`, `metal/Runtime.swift` (каркас), `metal/Renderer.swift`
(каркас), `metal/Contracts.swift`, `metal/Common.metal`, `metal/Probe.metal`, `Info.plist`, `build.sh`, `@objc`-имя в
`DelamainSaver.swift`.
Что делает: `DelamainLiveView` с ключом `renderer`; в `metal` — `CAMetalLayer`, анимированная тест-карта (сетка,
градиент, движущийся квадрат, крупный счётчик кадров), синтетическая нагрузка (250 тыс. треугольников + MSAA 4× +
проходы 960×540 по графу §3.2), `CATextLayer` поверх с `presentsWithTransaction`, компиляция MSL при запуске, дамп кадра
через blit, диагностика §3.9 (включая ожидание `nextDrawable`), запасной `legacy`. `Contracts.swift` фиксирует
`PainterAPI` (зеркало `painter.js`), `SimModule {update(now:dt:); draw(now:painter:)}`, `SimFrame`, `LiveWorld`
(что S5–S7 читают из S4) и точки расширения `HUDProvider`, `PainterPass`, `FrameScenario` (§3.10).
DoD:
1. **Видно на экране**, на каждом дисплее: снимок `screencapture -x` во время показа (разрешение «Запись экрана»
   для терминала даёт владелец) или фото/видео владельца, где виден движущийся квадрат, и счётчик кадров на экране
   совпадает со счётчиком в PNG-дампе того же момента. Один только дамп этого не доказывает: он читает drawable, а не
   экран — именно так незаметно «работал» бы WKWebView.
2. PNG из `$TMPDIR` контейнера показывает тест-карту и текст оверлея; два дампа с разницей ≥ 2 с различаются.
3. 60 с показа: в логе `hub-viz -v` пинги `fps ≥ 29`, `gpu_ms`, `cpu_ms`, `drawable_wait_ms` p95 и максимум, видимость
   каждого view; CPU процесса по `ps` (только чтение) записан.
4. Превью в Системных настройках рисует без падений.
5. После выхода из заставки процесс не рисует (пинги прекращаются, CPU ≈ 0) — проверка `willstop`.
6. Пинг показывает `time` шейдера < 10 в первые секунды показа: часы — от старта `CityRuntime`, не от включения
   системы (§3.1).
7. С `renderer=legacy` поведение прежнее; при сломанном шейдере (тестовый ключ) включается `legacy`.
Ограничение: установка в `~/Library/Screen Savers` и остановка `legacyScreenSaver` по pid — действия владельца или с
его явного разрешения; срез готовит сборку, шаги и скрипт проверки, но сам их не выполняет без разрешения.

**S2. Запекание и статический город.** Файлы: `metal/stub-webgl.mjs`, `metal/bake.mjs`, `metal/SceneData.swift`,
`metal/Static.metal`, `metal/Renderer.swift` (проходы, после каркаса S1), `tests/s2-*`, `tests/metal-frame.swift`,
`tests/compare.py`. Зависит от S1.
DoD: `bake.mjs` воспроизводит размеры §1.10 и падает при изменённом формате; первым коммитом — `stub-webgl.mjs` и
замороженные типы `sim.json`; `SceneData` загружает `city.bin` и `sim.json`; `metal-frame` рисует город при `lift = 0`,
`winState0`, `traffic = 0`; на видах `home`, `plaza 3×`, `towers 6×` при T = 1000 и 5300 мс сравнение с эталоном WebGL
(§5.2) проходит пороги статики §5.3; контактный лист сохранён.

**S3. Painter.** Файлы: `metal/Painter.swift`, `metal/Painter.metal`, `tests/s3-*`. Зависит от S2 (`stub-webgl.mjs`,
проходы `Renderer`, `metal-frame`) и `PainterPass` из S1.
DoD: сценарий из ≥ 40 вызовов (все фигуры, оба градиента, ленты с закрытием и концами, `trail`, `uplight`, круг
режима 7, `drawImage`, `save/restore/translate/scale/rotate`, `lighter`) даёт в Swift те же **потоки каждого прохода**
(мягкий и резкий), что JS-поток, разложенный по флагу `glow` батчей: то же число вершин, |Δ| ≤ 1e-4; число батчей в
каждом потоке = числу смен текстуры/смешивания; тест-карта painter поверх статики в `metal-frame` проходит пороги painter
§5.3; 210 тыс. вершин тесселируются ≤ 3 мс (`-O`, M5 Pro).

**S4. Состояние, Feed, камера, HUD.** Файлы: `metal/LiveState.swift`, `metal/Camera.swift`, `metal/Windows.swift`,
`metal/HUD.swift`, правки `Feed.swift` (поле `celebrations`, `/history?hours=168`, `/city`), `tests/fixtures/`,
`tests/s4-*`. Зависит от S1.
DoD: фикстура записана один раз в файлы (`/state`, `/city`, `/history?hours=168` с `viz/tests/gl/serve.py` + сценарий
строк журнала с метками времени) и кормит обе стороны; на ней Swift и JS (`s4-state-parity.mjs`, модули в `vm`)
дают одинаковые стадии, хабы (здание, `ctx`, вопросы), кабины, тепло районов (допуск 1e-9), открытые тревоги, проект
стадии (включая `codex-backlog-20261023`); `updateWindows`/`cascade` при шаге 1/60 дают массивы состояния окон с
|Δ| ≤ 1e-6; камера `focus/moveCamera/clampCamera/cameraView` совпадает с JS на скрипте событий до 1e-9;
`HUDProvider` выдаёт бренд, строку машин, LIVE, легенду, ростер, тикер, названия районов, вывески хабов и табличку
владельца — видны в дампе кадра пути S1.

**S5. Такси, машины, площадки, эффекты прибытия.** Файлы: `metal/Aquarium.swift`, `metal/Flight.swift`,
`metal/Lighting.swift`, `tests/s5-*`. Код — после первых коммитов S2 и S4; визуальный DoD — после слияния S2+S3+S4.
DoD: `flight.plan/sample/ceiling`, `updateRoadTraffic`, `createArrivalWalls`, `arrivalFrame`, `landing.*` совпадают с JS
(1e-9) на 200 случайных входах; сценарий фикстуры (30 работников, 60 строк журнала, 120 с, шаг 1/60) в
`s5-sim-parity.mjs` совпадает по числу вызовов ГСЧ, позициям такси (1e-6), занятости слотов, моментам посадок (±1 шаг) и
потокам painter на каждом 30-м шаге (то же число вершин, |Δ| ≤ 1e-4); первое расхождение — в отчёт; кадры сценария в
`metal-frame` против детерминированной live-страницы (§5.2) проходят пороги живых сцен §5.3.

**S6. Хабы, рост, подъём зданий.** Файлы: `metal/Hubs.swift`, `metal/Growth.swift`, `tests/s6-*`. Как S5.
DoD: `hubHeightFactor, scalableHub, scaledBuilding, raiseClearance, hubGeometry, hubSignal, liftPoint, displayColour`
совпадают с JS (1e-9); `lift[]` совпадает с `growth.point` для всех 3937 зданий на `/city` фикстуры; анимация роста
(3 с, 10 с между изменениями, reduce motion — сразу) совпадает с `main.js hubHeights` (1e-9); кадры четырёх хабов
(свежий, 175k с вопросом, 350k, закрытый) по образцу `viz/tests/gl/hub-height-headless.cjs` проходят пороги живых сцен.

**S7. Фейерверки и «работа в районе».** Файлы: `metal/Celebrations.swift`, `metal/DistrictWork.swift`, `tests/s7-*`.
Как S5.
Также окна работающего района: `main.js setWorkWindows/writeWorkWindows`, `win` на `workVao` и `workHalo` (программа 14,
§1.3; хеш GLSL в `Static.metal` её уже покрывает, предупреждение `s2-bake-check` о ней не сработает — §4.4).
DoD: `schedule, particles, passGain, centralPlots, durationOf, levelOf, at, pick, stream` совпадают с JS (1e-9);
окна района и `workHalo` на уровнях 0–3 проходят пороги живых сцен;
PR, merge, release в замороженные моменты (приём `window.__t` из `celebrations-headless.cjs`) и уровни 0–3
`district-work` проходят пороги живых сцен; бюджет 1500 частиц соблюдается; вспышка окон при релизе — по решению §6.
Решение хаба по ревью S7 (2026-12-02): бюджет 1500 следует странице. `celebrations.js` при урезании оставляет не меньше
20 % и не меньше 4 звёзд на залп, поэтому счёт живых частиц в сценарии `s7-parity` доходит до ~1545 на обеих сторонах,
рисуется ≤ 320 за кадр; порт повторяет страницу, это не DEVIATION.

**S8. Сборка целого и приёмка.** Файлы: `metal/Runtime.swift` (шаг симуляции, общий кадр), `metal/LiveView.swift`
(финальное переключение), `tests/live-ref.cjs`, `viz/README.md` (раздел saver), `CHANGELOG.md` по правилам репозитория.
DoD: в хосте 10 мин живого журнала на фикстурном сервере: бюджет §3.12 (пинги + `ps`); 3 цикла старт/стоп заставки —
память процесса стабильна; запасной режим включается при остановленном сервере и возвращается; живые сцены
фикстуры (§5.2) проходят пороги; контактный лист «Chrome live-страница | дамп saver из хоста» передан владельцу на
просмотр; после принятия владельцем — `renderer` по умолчанию `metal`.
Из ревью S6 (решение хаба 2026-12-02), что S8 делает дополнительно:
(1) зарегистрировать `HubsModule` в Runtime и выставить `live.hubLights`, иначе HUD-подписи остаются на якоре `scene.json` под
поднятым хабом (маркер в `LiveState.signAnchor`); (2) связать `HubHeights.onClearance`/`onWalls`/`hubShape` с планировщиком S5:
`FlightPlanner.Obstacle` у S5 — структура с `let`-полями, а `raiseClearance` требует `ClearanceObstacle: AnyObject` с изменяемыми
`height`/`polygon` — сделать `Obstacle` классом, соответствующим `ClearanceObstacle`, и взять `GrowthBuilding` там, где S5 берёт
`SimBuilding` (или добавить `SimBuilding(GrowthBuilding)`), не пересобирая планировщик целиком, как не делает страница;
(3) огни хабов (кольцо, маяк, вопрос, цвет) в пиксельных кадрах — `HubLights` через painter S3 в `s6-frame` и `api.hubs.set` в
`s6-ref.html`; в кадрах S6 их нет, огни проверены только паритетом потока вызовов painter; (4) порог по вырезке хаба (§5.3) на
кадрах живых сцен с поднятыми хабами.

### 4.3 Риски

Пять главных:

| # | Риск | Последствие | Что делаем |
|---|---|---|---|
| 1 | `CAMetalLayer` в `legacyScreenSaver` на macOS 26 не композитится, тикает редко или рвётся (WKWebView там не работает; известны зависшие экземпляры хоста и рывки Metal при 60 fps на ProMotion) | весь порт бесполезен | S1 первым: снимок экрана (или фото владельца) со счётчиком кадров, совпадающим с дампом, пинги частоты и ожидания drawable, проверка остановки; при провале — назад к владельцу до любой другой работы |
| 2 | Порт ~140 КБ плотного JS в ~6–7 тыс. строк Swift расходится в поведении и отстаёт от web, который активно меняют | «не тот город», дорогая поддержка | детерминированный порт модуль в модуль, паритет в Node без браузера (чистые функции + сценарии + потоки painter с допуском, счёт вызовов ГСЧ), SHA-256 источника в шапке каждого файла |
| 3 | Цветовой конвейер: sRGB, премультипликация, MSAA, точность глубины glow, fast-math, переворот uv | видимая разница в яркости, ореолах, краях | правила §3.5, пиксельный паритет статики и тест-карты painter в S2/S3 с порогами |
| 4 | Бюджет CPU/GPU/энергии при 3456×2234, двух view и пиках фейерверков | заставка греет и тратит батарею — повтор причины отказа от WKWebView | общая симуляция на процесс, скрытые view не рисуют и не берут drawable, 30 fps, bloom 960×540 как в web, painter двумя потоками (единицы вызовов вместо сотен), телеметрия в пингах, калибровка в S1, подтверждение в S8 |
| 5 | Слепое пятно проверки: `CALayer.render(in:)` не видит Metal, CA-подписи могут отставать на кадр | нечем доказать картинку в хосте | blit-чтение кадра + наложение HUD, `presentsWithTransaction`, `metal-frame` вне хоста |

Остальные: `node` становится зависимостью сборки; `sim.json` может грузиться дольше 300 мс (бинарные секции);
кэш хоста держит старую сборку (README уже предписывает перезапуск `legacyScreenSaver`); ATS хоста блокирует
нелокальный `http://` сервер (уже в README); компиляция MSL в песочнице хоста (проверяется в S1).

---

### 4.4 Страница сдвинулась после `4aa6d64` (синхронизация с #177, 2026-11-30)

Порт S2 и S4 приведён к `claude/city-1-1-0` после коммитов ниже. Что из них — S2/S4 и перенесено сейчас, а что
подберут следующие срезы («page moved, slice Sx picks it up»):

| Коммит | Изменение страницы | Где |
|---|---|---|
| `21e286c` | `main.js`: окна работающего района — свой `workVao` (те же форматы, что у окон) и аддитивная программа `workHalo`; рисуются, только пока район работает | S2: `bake.mjs` берёт первый буфер каждого оконного формата (теперь их 3 `uv2` и по 2 инстансных) и сверяет длины с числом окон; статическая GLSL не менялась, хеш в `Static.metal` обновлён с пометкой. Сами окна и `workHalo` — **S7** |
| `21e286c`, `52b1022` | `district-work.js`: район светится окнами от башни, а не заливкой | **S7** |
| `52b1022` | `live.js hubSign`: над вывеской хаба с открытым вопросом/блокером резервируется место под значок (`icon = max(40·UI, 52·k)`), `t.sign` | S4: `HUD.swift` + `LiveState.alerted`, `LiveTower.sign` |
| `52b1022` | `runtime.js drawAlerts`: значок тревоги стоит на вывеске хаба, цвет проекта, крупнее | **S5** (читает `LiveTower.sign`) |
| `52b1022` | `flight.js`: подъём и заход — дуги (`climb`, `approach`, `z` в `sample`); `runtime.js stepFlyers`: крен, разворот | **S5** |
| `7c518d0`, `52b1022` | `runtime.js`: такси заметнее (`DRONE`, ореол, контур, `CARGO_PX`), груз в трансформе такси, посадки слабее (`LANDING_GAIN`, меньше кольца/столб), `arrive` — beam слабее | **S5** |
| `e08262a` | `runtime.js glideTo/stepGlide`: демо-кадрирование пожара и фейерверка — плавный перелёт камеры вместо скачка | N/A для saver (было S7): вызывают только `capture-response.js` и `tour.js`, оба вне saver; `celebrations.js` не вызывает (ревью S7, F6) |
| `e08262a` | `capture-response.js extinguishDemo` (`OUT`), `painter.js stroke(mode)` | `extinguishDemo` — N/A для saver (было S7; `capture-response.js` вне saver, §1.1, §1.6); painter — **S3** (параметр режима ленты) |
| `e08262a`, `52b1022`, `7c518d0` | `tour.js`, `viz.html` загрузка `?tour=1`, демо-такси в ростере/счётчиках/`onMap` (`demoCabs`) | нет (тестовый стенд `panel=1, demo=…`; в saver его нет, `demoCabs()` всегда пуст). `s4-state-parity.mjs` выносит `demoCabs` из страницы, чтобы `counts()` работал как на странице |
| `46eb81c` | `viz/README.md` | — |

## 5. Метод паритета

Два слоя: данные сравниваются без браузера и с малым допуском, пиксели — для рендерера и живых сцен.

### 5.1 Данные (Node, без браузера)

1. Геометрия: `city.bin` строится настоящим `main.js`, поэтому совпадает по построению; `s2-bake-check.mjs` сверяет
   размеры и хеши с перехватом буферов той же заглушкой `stub-webgl.mjs`.
2. Чистые функции (S4–S7, у каждого свой `sN-*-parity.mjs` и Swift-CLI `sN-dump`): JS-модули (`flight.js`,
   `lighting.js`, `hubs.js`, `growth.js`, экспорт `celebrations.js`, `district-work.js`, `model.js`, `alerts.js`)
   на фиксированных входах против Swift с допуском 1e-9.
3. Сценарии: `runtime.js` + `painter.js` в `vm` с заглушками глобалей `viz.html` и `stub-webgl.mjs` (как зонд §1.10);
   одинаковые записанные `/state`, `/city`, `/history`, строки журнала и шаги 1/60 с. Сверяются число вызовов ГСЧ,
   состояние такси и слотов, потоки painter каждого прохода (то же число вершин, |Δ| ≤ 1e-4). Хеш не годится: V8 и
   libm macOS не обязаны совпадать в последнем бите sin/cos/pow/exp. Провал — первое расхождение в числе вызовов ГСЧ
   или числе вершин; номер шага — в отчёт.

### 5.2 Эталонные кадры WebGL

- Chrome через Playwright, как существующие `viz/tests/gl/*-headless.cjs` (`--use-angle=metal`), viewport 1728×1117,
  `deviceScaleFactor 2` → холст 3456×2234.
- Статика: страница `tests/s2-ref.html` импортирует `main.js` с `{auto:false, controls:false}` (как live: без
  `padMesh`); `api.view(z,x,y)`; `api.render(T)`; сразу в той же задаче `canvas.toDataURL('image/png')` (без
  `preserveDrawingBuffer` чтение в той же задаче корректно). Виды — как в `viz/assets/gl/capture.cjs`: `home`,
  `plaza 3× (680,310)`, `towers 6× (850,205)`; T = 1000 и 5300 мс (другой кадр рекламы и фаза отражений).
  Состояние окон `winState0`, `lift=0`, `traffic=0`, reduce motion выключен.
- Тест-карта painter: тот же сценарий вызовов, что в `s3-painter-parity.mjs`, через `api.painter` перед `api.render(T)`.
- Живые сцены (S5–S8): `tests/live-ref.cjs` по образцу `viz/tests/gl/default-parity.cjs` — подменены `Date`,
  `performance.now`, `requestAnimationFrame`, `Math.random`; `/state`, `/city`, `/history` отдаются из `tests/fixtures/`,
  `/events` оборван, строки журнала подаются скриптом; кадры двигаются `window.__step(t)` с шагом 1/60 с. Swift
  (`metal-frame` + `FrameScenario` среза) получает те же входы и шаги, поэтому сравнение метрикой честное.
  Для отдельных эффектов — заморозка времени модуля (`window.__t` из `celebrations-headless.cjs`).

### 5.3 Метрика и пороги

`compare.py` (PIL + numpy, оба есть): на паре 3456×2234 sRGB 8 бит —
PSNR; средняя абсолютная ошибка; p99 абсолютной ошибки; доля пикселей с max(|ΔR|,|ΔG|,|ΔB|) > 16, сырая и с допуском
сдвига ±1 px (минимум разницы по 9 сдвигам — прощает различия растеризации и MSAA на рёбрах); тепловая карта |Δ|×4.

| Сцена | PSNR | Доля пикселей > 16 (с допуском ±1 px) | MAE | Максимум MAE по плиткам 128 px |
|---|---|---|---|---|
| статика | ≥ 38 дБ | ≤ 0,5 % | ≤ 0,30 | ≤ 2,5 |
| тест-карта painter | ≥ 32 дБ | ≤ 1 % | — (подбирается в S3) | — |
| живые сцены (детерминированная live-страница) | ≥ 32 дБ | ≤ 1 % | — (подбирается в S5) | — |

MAE — средняя |Δ| по всем каналам в уровнях 0…255; MAE плитки — то же внутри плитки 128×128 px (крайние плитки
неполные), берётся максимум по кадру.

*Решение 2026-11-30, ревью S2 (ревьюер вправе по §4.1; принято хабом):* для статики добавлены пороги MAE ≤ 0,30 и
MAE плитки ≤ 2,5; PSNR и доля не меняются. Причина — мутации `Static.metal`: PSNR и доля пропускали тонкие ошибки тона,
glow, отражений и дизеринга. База S2 (6 видов): MAE 0,10–0,19, MAE плитки ≤ 1,65.

| Мутация | Было (PSNR / доля) | Стало: MAE / MAE плитки, худший вид | Новый итог |
|---|---|---|---|
| яркость solid ×0,95 | PASS на home и plaza (towers 36,97 дБ — FAIL) | 1,41–2,03 / 3,55–5,48 | FAIL 6/6 |
| убран дизеринг combine | PASS | 0,32–0,48 / ≤ 1,74 | FAIL 6/6 (по MAE) |
| отражения 0,78 → 0,70 | PASS | home 0,27 / 3,23 | FAIL home ×2 (по плитке; на plaza и towers воды нет) |
| glow ×0,9 в combine | home PASS | home 0,67 / 10,3 | FAIL (home и plaza) |
| полоса сканирования голограммы → 1,0 | home и plaza-5300 PASS | home 0,22 / 6,1 | FAIL (по плитке) |

Все строки — перемер при внесении порога: мутация `Static.metal` в копии ресурсов бандла, `metal-frame`, `compare.py`
текущей версии против эталона Chrome, перезахваченного в том же прогоне (glow и полоса — виды home и plaza). Исходная
таблица ревьюера — `coordinator/work/review-metal-s2-REPORT.md`, §3.

*Решение 2026-12-02, ревью S6 (хаб; ревьюер рекомендовал, пороги выше не ослаблены):* для кадров с поднятыми хабами (S6 и живые
сцены S8) к порогам выше добавляется порог по кадру хаба: PSNR ≥ 45 дБ на вырезке — ограничивающем прямоугольнике поднятого
хаба плюс поле, так что крыша и линия земли внутри (`tests/s6-crop.py`; прямоугольник пишет `s6-capture-ref.cjs` в `spec.json`
после проверки, что он целиком в кадре после `clampCamera`). Причина: пороги целого кадра не видят высоту хаба — хаб занимает
малую часть кадра. Мутации ревьюера A (коэффициент 1,9 вместо 2,0: целый кадр 41,79 дБ — PASS, вырезка 32,13 дБ — FAIL) и B
(`lift[]` × 0,93: целый кадр 43,08 / 39,15 дБ — PASS, вырезка 33,71 / 32,83 дБ — FAIL) проходят пороги выше и падают на вырезке;
коэффициент 1,5 вместо 2,4 даёт 35 дБ целого кадра (PASS). Порт на вырезке: 48,6–51,2 дБ (запас 3,6–6 дБ), на целом кадре 43,8–49,3 дБ. Каждый кадр выбирается пробой: хаб, поднятый и плоский, должен давать разные вырезки (PSNR < 35 дБ), иначе его закрывает соседнее здание и кадр ничего не проверяет. Отрицательные контроли
проверяются по кадрам, а не «хотя бы один FAIL»: lift 0 роняет каждый кадр, где коэффициент не 1; мутация коэффициента — ровно
кадры 175k и 350k.

Пороги фиксируются этим документом до начала S2. Если срез их не проходит, он не ослабляет их сам: отчёт с
тепловыми картами уходит ревьюеру или владельцу, решение и его причина записываются сюда.

### 5.4 Контактный лист

Строки — виды (home, plaza, towers, painter-карта, живые сцены S5–S7); столбцы — WebGL | Metal | тепловая карта;
подпись — вид, T, PSNR, доли. Для приёмки S8 дополнительно — лист «Chrome live-страница на живом фикстурном сервере |
дамп saver из хоста» в близкие моменты: здесь время событий не совпадает, метрики нет, это материал для взгляда
владельца. Файлы — в `coordinator/work/shots/metal-*` стадии.

---

## 6. Вопросы владельцу и follow-ups

Решения, которые документ не принимает за владельца:

1. **Вспышка окон при релизе.** `celebrations.js:214` передаёт в `groundDistance` запись окна `[quad, rgb, layer, d]`
   вместо точки; расстояние `NaN`, альфа окна главных зданий становится `NaN` на всё время релиза (проверено в Node).
   Что видно в браузере, зависит от GPU (вероятно, окна гаснут). Предложение: в порте сделать задуманное (центр окна),
   отметить отклонение; дефект web — отдельной правкой, не в этом порте.
2. **Якорь таблички владельца.** Web ищет точку hit-тестом моделей mapcity; предлагаю верх башни владельца
   (`aq.owner.p` − 12 px) как допустимое отклонение — на просмотр.
3. **Пороги запасного режима** (15 с без `/state` на старте, 60 с без сервера в работе) — предложение.
4. **`node` в сборке saver** — новая зависимость `build.sh`.

Follow-ups (не в этом порте): `equipment` и `landingPads` в `scene.json` (0,9 МБ) рендером не используются;
режим painter 3 (`gpuBeam`) мёртвый.
