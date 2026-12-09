#!/usr/bin/env bash
# Тестовый рендер part01 (5 с): голос -> замер -> видео под голос -> громкость -> проверка -> загрузка в «Готовые».
# Запускать в Codespace, где настроен rclone-remote `gdrive:`.
# Пишет только в claude-work/tmp (удаляется в конце) и в lock-файл /tmp/render.lock.
#
# Переменные (необязательные):
#   VOICE_REL      путь к голосу внутри «Референсы»
#   TEST_SEC       длительность теста, по умолчанию 5
#   FPS            частота кадров, по умолчанию 24
#   WHISPER_BIN    путь к whisper-cli (или main) из whisper.cpp
#   WHISPER_MODEL  путь к модели ggml-*.bin
#   SEARCH_ROOTS   где искать whisper.cpp, по умолчанию «/workspaces/-mi-mobile. /workspaces/whisper.cpp»
#   PY_WHISPER_MODEL  модель для faster_whisper / whisper, по умолчанию base
# Распознавание речи: whisper.cpp -> Python faster_whisper -> Python whisper.
# Если ни одного движка нет — предупреждение, загрузка всё равно идёт.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TMP="$HERE/tmp"
REMOTE="gdrive:Claude AI-Video-Studio"
REFS="$REMOTE/Референсы"
DEST="$REMOTE/Готовые"
VIDEO_REL="ASMus_Vault_01_Subsea_Cables_1080p.mp4"
VOICE_REL="${VOICE_REL:-Голоса_Kokoro_82M/06_ASMus_Blend_Fenrir60_Michael40.mp3}"
TEST_SEC="${TEST_SEC:-5}"
FPS="${FPS:-24}"
OUT="$TMP/part01_test.mp4"

log()  { printf '\n== %s\n' "$*"; }
die()  { printf 'ОШИБКА: %s\n' "$*" >&2; exit 1; }

cleanup() { rm -rf "$TMP"; }
trap cleanup EXIT

# --- 0. Предпроверка -------------------------------------------------------
for c in rclone ffmpeg ffprobe flock awk; do
  command -v "$c" >/dev/null || die "не найдено: $c"
done
rclone listremotes | grep -qx 'gdrive:' || die "rclone-remote gdrive: не настроен"

# --- Поиск движка распознавания (не обязателен) ---
SEARCH_ROOTS="${SEARCH_ROOTS:-/workspaces/-mi-mobile. /workspaces/whisper.cpp}"
roots=(); for r in $SEARCH_ROOTS; do [ -d "$r" ] && roots+=("$r"); done
find_in_roots() {  # find_in_roots <find-выражение…>; печатает пути, без node_modules/.git
  [ "${#roots[@]}" -gt 0 ] || return 0
  find "${roots[@]}" \( -name node_modules -o -name .git \) -prune -o "$@" -print 2>/dev/null || true
}

if [ -z "${WHISPER_BIN:-}" ]; then
  WHISPER_BIN="$(command -v whisper-cli || true)"
  [ -n "$WHISPER_BIN" ] || WHISPER_BIN="$(find_in_roots -type f -name whisper-cli -perm -u+x | head -n1)"
  # старое имя бинарника whisper.cpp — только внутри каталогов с «whisper» в пути
  [ -n "$WHISPER_BIN" ] || WHISPER_BIN="$(find_in_roots -type f -name main -perm -u+x -path '*whisper*' | head -n1)"
fi
if [ -z "${WHISPER_MODEL:-}" ]; then
  WHISPER_MODEL="$(find_in_roots -type f -name 'ggml-*.bin' -size +1M | head -n1)"
fi

PY=""; command -v python3 >/dev/null && PY=python3
ENGINES=()
if [ -x "${WHISPER_BIN:-}" ] && [ -f "${WHISPER_MODEL:-}" ]; then ENGINES+=(cpp); fi
if [ -n "$PY" ] && "$PY" -c 'import faster_whisper' 2>/dev/null; then ENGINES+=(faster_whisper); fi
if [ -n "$PY" ] && "$PY" -c 'import whisper' 2>/dev/null; then ENGINES+=(whisper); fi
echo "whisper.cpp: бинарник=${WHISPER_BIN:-нет}, модель=${WHISPER_MODEL:-нет}"
echo "Движки распознавания: ${ENGINES[*]:-нет}"

# Голос: точный путь, иначе ищем 06_ASMus_Blend_Fenrir60_Michael40.mp3 в папке Голоса_Kokoro*
if ! rclone lsf "$REFS/$VOICE_REL" >/dev/null 2>&1 || [ -z "$(rclone lsf "$REFS/$VOICE_REL" 2>/dev/null)" ]; then
  echo "Голос по пути «$VOICE_REL» не найден, ищу по шаблону…"
  mapfile -t found < <(rclone lsf -R --files-only --include 'Голоса_Kokoro*/06_ASMus_Blend_Fenrir60_Michael40.mp3' "$REFS")
  [ "${#found[@]}" -eq 1 ] || { printf '  кандидаты: %s\n' "${found[@]:-нет}"; die "задайте VOICE_REL явно"; }
  VOICE_REL="${found[0]}"
fi
echo "Видео: $VIDEO_REL"
echo "Голос: $VOICE_REL"

# --- 1. Копирование только двух файлов -------------------------------------
log "1. Копирую исходники в $TMP"
mkdir -p "$TMP"
rclone copyto "$REFS/$VIDEO_REL" "$TMP/video.mp4"
rclone copyto "$REFS/$VOICE_REL" "$TMP/voice_src.mp3"

# --- 2. Голос и замер длительности ------------------------------------------
log "2. Голос: первые ${TEST_SEC} с, нормализация −16 LUFS, замер"
ffmpeg -hide_banner -loglevel error -y -i "$TMP/voice_src.mp3" -t "$TEST_SEC" \
  -af "loudnorm=I=-16:TP=-1.5:LRA=11" -ar 48000 -ac 2 "$TMP/voice.wav"
DUR="$(ffprobe -v error -show_entries format=duration -of csv=p=0 "$TMP/voice.wav")"
echo "Длительность голоса: ${DUR} с"

# --- 3. Видео под голос + финальная громкость + сборка ---------------------
log "3. Рендер part01_test.mp4 (pillarbox 1920x1080, ${FPS} fps, микс −14 LUFS, пик ≤ −1 dBFS)"
flock /tmp/render.lock ffmpeg -hide_banner -loglevel error -y \
  -i "$TMP/video.mp4" -i "$TMP/voice.wav" \
  -filter_complex "[0:v]trim=duration=${DUR},setpts=PTS-STARTPTS,scale=1920:1080:force_original_aspect_ratio=decrease,pad=1920:1080:(ow-iw)/2:(oh-ih)/2:black,setsar=1,fps=${FPS}[v];[1:a]loudnorm=I=-14:TP=-1.5:LRA=11,aresample=48000[a]" \
  -map "[v]" -map "[a]" -t "$DUR" -sn \
  -c:v libx264 -preset medium -crf 18 -pix_fmt yuv420p \
  -c:a aac -b:a 192k -movflags +faststart "$OUT"

# --- 4. Проверка -------------------------------------------------------------
log "4. Проверка"
fail=0

OUT_DUR="$(ffprobe -v error -show_entries format=duration -of csv=p=0 "$OUT")"
echo "Длительность ролика: ${OUT_DUR} с (голос ${DUR} с)"
awk -v a="$OUT_DUR" -v b="$DUR" 'BEGIN{d=a-b; if(d<0)d=-d; exit !(d<=0.15)}' \
  || { echo "  ✗ длительность видео не совпадает с голосом"; fail=1; }

SUBS="$(ffprobe -v error -select_streams s -show_entries stream=index -of csv=p=0 "$OUT")"
[ -z "$SUBS" ] && echo "  ✓ дорожек субтитров нет" || { echo "  ✗ есть дорожка субтитров"; fail=1; }
echo "  (вшитые в картинку субтитры автоматически не определить — проверить глазами)"

LOUD="$(ffmpeg -hide_banner -nostats -i "$OUT" -af ebur128=peak=true -f null - 2>&1)"
I="$(printf '%s\n' "$LOUD" | awk '/Integrated loudness:/{f=1} f&&/I:/{print $2; exit}')"
TP="$(printf '%s\n' "$LOUD" | awk '/True peak:/{f=1} f&&/Peak:/{print $2; exit}')"
echo "Громкость: ${I} LUFS, true peak: ${TP} dBTP"
awk -v i="$I" 'BEGIN{exit !(i>=-15.5 && i<=-12.5)}' && echo "  ✓ громкость около −14 LUFS" \
  || { echo "  ✗ громкость вне −14 ±1.5 LUFS"; fail=1; }
awk -v p="$TP" 'BEGIN{exit !(p<=-1.0)}' && echo "  ✓ пик ≤ −1 dBFS" \
  || { echo "  ✗ пик выше −1 dBFS"; fail=1; }

ffmpeg -hide_banner -loglevel error -y -i "$OUT" -vn -ac 1 -ar 16000 "$TMP/check16k.wav"

run_engine() {  # run_engine <движок> -> текст в $TMP/transcript.txt, stderr в $TMP/asr.err
  rm -f "$TMP/transcript.txt"
  case "$1" in
    cpp)
      "$WHISPER_BIN" -m "$WHISPER_MODEL" -f "$TMP/check16k.wav" -nt -otxt -of "$TMP/transcript" \
        >/dev/null 2>"$TMP/asr.err" ;;
    faster_whisper)
      "$PY" - "$TMP/check16k.wav" "$TMP/transcript.txt" "${PY_WHISPER_MODEL:-base}" 2>"$TMP/asr.err" <<'PY'
import sys
from faster_whisper import WhisperModel
wav, out, model = sys.argv[1:4]
segs, _ = WhisperModel(model, device="cpu", compute_type="int8").transcribe(wav)
open(out, "w").write(" ".join(s.text.strip() for s in segs))
PY
      ;;
    whisper)
      "$PY" - "$TMP/check16k.wav" "$TMP/transcript.txt" "${PY_WHISPER_MODEL:-base}" 2>"$TMP/asr.err" <<'PY'
import sys, whisper
wav, out, model = sys.argv[1:4]
open(out, "w").write(whisper.load_model(model).transcribe(wav, fp16=False)["text"].strip())
PY
      ;;
  esac
}

ASR_USED=""
for eng in "${ENGINES[@]}"; do
  echo "Распознавание: $eng…"
  if run_engine "$eng"; then ASR_USED="$eng"; break; fi
  echo "  ⚠ движок $eng завершился с ошибкой, stderr:" >&2
  sed 's/^/    /' "$TMP/asr.err" >&2
done

if [ -z "$ASR_USED" ]; then
  echo "  ⚠ ПРЕДУПРЕЖДЕНИЕ: нет рабочего движка распознавания (whisper.cpp / faster_whisper / whisper)." >&2
  echo "    Проверка речи пропущена — ролик всё равно будет загружен." >&2
else
  TEXT="$(tr -s '[:space:]' ' ' < "$TMP/transcript.txt" 2>/dev/null || true)"
  echo "Распознано ($ASR_USED): «${TEXT# }»"
  [ -n "${TEXT// /}" ] && echo "  ✓ речь распознана" || { echo "  ✗ речь не распознана"; fail=1; }
fi

[ "$fail" -eq 0 ] || die "проверка не пройдена — в «Готовые» ничего не загружено"

# --- 5. Загрузка -------------------------------------------------------------
log "5. Загружаю в «Готовые»"
rclone copyto "$OUT" "$DEST/part01_test.mp4"
rclone lsl "$DEST/part01_test.mp4"

log "Готово. $TMP будет удалена."
