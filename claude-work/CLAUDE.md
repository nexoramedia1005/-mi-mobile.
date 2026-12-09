# Правила для Claude

1. Пиши и меняй файлы только внутри `claude-work/`.
2. Не трогай `main`, корень репозитория, `autopilot.sh`, `studio`, `remotion-studio`, `OpenMontage`, `kokoro_tts`, `whisper.cpp`, `video-use`, `.agents`, `.claude` и `~/.bashrc`.
3. У тебя нет прямого доступа к Google Диску и Codespace — не используй `gh codespace ssh` и `G:\`.
4. Исходники лежат на Google Диске в `Claude AI-Video-Studio` (`референсы`, `исходники`), готовые ролики уходят в `готовые` через `rclone` в Codespace.
5. Всегда сначала делай тестовый рендер на 5–10 секунд.
