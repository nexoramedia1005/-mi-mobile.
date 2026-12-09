#!/usr/bin/env bash
# Боевая сборка part01 по claude-work/ASMus_навыки_монтажа.md (раздел 9):
#   голос -> замер длительности -> видео под голос -> громкость -> проверка -> «Готовые/cc_part01.mp4».
# Запускать в Codespace из любой папки: bash claude-work/part01.sh [--test]
#   --test  собрать только первые TEST_SEC секунд и загрузить как cc_part01_test.mp4 (правило 5 CLAUDE.md)
# Пишет только в claude-work/tmp (удаляется в конце) и в lock-файл /tmp/render.lock.
# OpenMontage, video-use и remotion-studio не используются.
#
# Переменные (необязательные):
#   VOICE_SRC      имя аудиофайла в «Исходники», если там их несколько
#   SHOT_SEC       длина одного кадра, по умолчанию 4 (гайд: 3–5 с)
#   FPS            частота кадров, по умолчанию 24
#   TEST_SEC       длительность для --test, по умолчанию 8
#   KEEP_TMP=1     не удалять claude-work/tmp (для отладки)
#   WHISPER_BIN / WHISPER_MODEL / SEARCH_ROOTS / PY_WHISPER_MODEL — см. раздел «Распознавание»
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(dirname "$HERE")"                 # корень репозитория (/workspaces/-mi-mobile.)
TMP="$HERE/tmp"
REMOTE="gdrive:Claude AI-Video-Studio"
SRC="$REMOTE/Исходники"
REFS="$REMOTE/Референсы"
DEST="$REMOTE/Готовые"
FALLBACK_VIDEO="ASMus_Vault_01_Subsea_Cables_1080p.mp4"
SHOT_SEC="${SHOT_SEC:-4}"
FPS="${FPS:-24}"
TEST_SEC="${TEST_SEC:-8}"
OUT_NAME="cc_part01.mp4"
TEST=0
[ "${1:-}" = "--test" ] && { TEST=1; OUT_NAME="cc_part01_test.mp4"; }
OUT="$TMP/$OUT_NAME"

PART01_TEXT="Almost everything you send across an ocean travels through a cable thinner than a garden hose. No satellites, no cloud magic — just glass fibers resting on dark seabed mud, four kilometers down. One dragged anchor can reroute half a continent's traffic in seconds."

log()  { printf '\n== %s\n' "$*"; }
die()  { printf 'ОШИБКА: %s\n' "$*" >&2; exit 1; }
dur()  { ffprobe -v error -show_entries format=duration -of csv=p=0 "$1"; }

cleanup() { [ "${KEEP_TMP:-0}" = 1 ] && echo "tmp сохранена: $TMP" || rm -rf "$TMP"; }
trap cleanup EXIT

# Двухпроходная нормализация громкости: loudnorm2 <вход> <выход> <LUFS> <TP>
loudnorm2() {
  local in=$1 out=$2 I=$3 TP=$4 j
  j="$(ffmpeg -hide_banner -nostats -i "$in" -af "loudnorm=I=$I:TP=$TP:LRA=11:print_format=json" -f null - 2>&1 \
       | awk '/^\{/{f=1} f{print} /^\}/{f=0}')"
  get() { printf '%s\n' "$j" | awk -F'"' -v k="$1" '$2==k{print $4}'; }
  [ -n "$(get input_i)" ] || { printf '%s\n' "$j" >&2; die "loudnorm: не удалось замерить $in"; }
  ffmpeg -hide_banner -loglevel error -y -i "$in" \
    -af "loudnorm=I=$I:TP=$TP:LRA=11:measured_I=$(get input_i):measured_TP=$(get input_tp):measured_LRA=$(get input_lra):measured_thresh=$(get input_thresh):offset=$(get target_offset):linear=true,aresample=48000" \
    -ar 48000 -ac 2 "$out"
}

# --- 0. Предпроверка -------------------------------------------------------
for c in rclone ffmpeg ffprobe flock awk; do
  command -v "$c" >/dev/null || die "не найдено: $c"
done
rclone listremotes | grep -qx 'gdrive:' || die "rclone-remote gdrive: не настроен"
PY=""; command -v python3 >/dev/null && PY=python3

# Распознавание: whisper.cpp (поиск по репозиторию) -> faster_whisper -> whisper; не обязательно
SEARCH_ROOTS="${SEARCH_ROOTS:-$ROOT /workspaces/whisper.cpp}"
roots=(); for r in $SEARCH_ROOTS; do [ -d "$r" ] && roots+=("$r"); done
find_in_roots() {
  [ "${#roots[@]}" -gt 0 ] || return 0
  find "${roots[@]}" \( -name node_modules -o -name .git -o -name tmp \) -prune -o "$@" -print 2>/dev/null || true
}
if [ -z "${WHISPER_BIN:-}" ]; then
  WHISPER_BIN="$(command -v whisper-cli || true)"
  [ -n "$WHISPER_BIN" ] || WHISPER_BIN="$(find_in_roots -type f -name whisper-cli -perm -u+x | head -n1)"
  [ -n "$WHISPER_BIN" ] || WHISPER_BIN="$(find_in_roots -type f -name main -perm -u+x -path '*whisper*' | head -n1)"
fi
[ -n "${WHISPER_MODEL:-}" ] || WHISPER_MODEL="$(find_in_roots -type f -name 'ggml-*.bin' -size +1M | head -n1)"
ENGINES=()
if [ -x "${WHISPER_BIN:-}" ] && [ -f "${WHISPER_MODEL:-}" ]; then ENGINES+=(cpp); fi
if [ -n "$PY" ] && "$PY" -c 'import faster_whisper' 2>/dev/null; then ENGINES+=(faster_whisper); fi
if [ -n "$PY" ] && "$PY" -c 'import whisper' 2>/dev/null; then ENGINES+=(whisper); fi
echo "whisper.cpp: бинарник=${WHISPER_BIN:-нет}, модель=${WHISPER_MODEL:-нет}"
echo "Движки распознавания: ${ENGINES[*]:-нет}"
[ "$TEST" = 1 ] && echo "РЕЖИМ ТЕСТА: первые ${TEST_SEC} с -> $OUT_NAME"

rm -rf "$TMP"; mkdir -p "$TMP"
printf '%s\n' "$PART01_TEXT" > "$TMP/part01.txt"

# --- 1. Голос ----------------------------------------------------------------
log "1. Голос"
mapfile -t AUDIOS < <(rclone lsf --files-only --ignore-case --include '*.{mp3,wav}' "$SRC")
VOICE_NAME="${VOICE_SRC:-}"
if [ -z "$VOICE_NAME" ] && [ "${#AUDIOS[@]}" -gt 0 ]; then
  mapfile -t p01 < <(printf '%s\n' "${AUDIOS[@]}" | grep -i 'part01' || true)
  if   [ "${#p01[@]}" -eq 1 ];    then VOICE_NAME="${p01[0]}"
  elif [ "${#AUDIOS[@]}" -eq 1 ]; then VOICE_NAME="${AUDIOS[0]}"
  else printf '  аудио в «Исходники»: %s\n' "${AUDIOS[@]}"; die "несколько аудиофайлов — задайте VOICE_SRC"
  fi
fi

if [ -n "$VOICE_NAME" ]; then
  echo "Беру голос из «Исходники»: $VOICE_NAME"
  ext="${VOICE_NAME##*.}"
  rclone copyto "$SRC/$VOICE_NAME" "$TMP/voice_src.${ext,,}"
  VOICE_RAW="$TMP/voice_src.${ext,,}"
else
  echo "Аудио в «Исходники» нет — озвучиваю текст part01 через kokoro_tts"
  [ -x "$ROOT/kokoro_tts/.venv/bin/python" ] || die "нет $ROOT/kokoro_tts/.venv/bin/python"
  [ -f "$ROOT/kokoro_tts/speak.py" ]         || die "нет $ROOT/kokoro_tts/speak.py"
  ( cd "$ROOT" && kokoro_tts/.venv/bin/python kokoro_tts/speak.py --voice asmus_vault \
      --text-file claude-work/tmp/part01.txt --out claude-work/tmp/voice.wav --speed 0.90 ) \
    || die "kokoro_tts завершился с ошибкой (stderr выше)"
  [ -s "$TMP/voice.wav" ] || die "kokoro_tts не создал claude-work/tmp/voice.wav"
  VOICE_RAW="$TMP/voice.wav"
fi

log "2. Голос −16 LUFS и замер длительности"
loudnorm2 "$VOICE_RAW" "$TMP/voice16.wav" -16 -1.5
if [ "$TEST" = 1 ]; then
  ffmpeg -hide_banner -loglevel error -y -i "$TMP/voice16.wav" -t "$TEST_SEC" "$TMP/voice16_t.wav"
  mv "$TMP/voice16_t.wav" "$TMP/voice16.wav"
fi
DUR="$(dur "$TMP/voice16.wav")"
echo "Длительность голоса: ${DUR} с"

# --- 3. Видео ---------------------------------------------------------------
log "3. Видео"
NSHOTS="$(awk -v d="$DUR" -v s="$SHOT_SEC" 'BEGIN{n=int(d/s); if(n*s<d)n++; if(n<1)n=1; print n}')"
mapfile -t VIDS < <(rclone lsf --files-only --ignore-case --include '*.{mp4,mov,mkv,m4v}' "$SRC" | sort)
mapfile -t p01 < <(printf '%s\n' "${VIDS[@]}" | grep -i 'part01' || true)
[ "${#p01[@]}" -gt 0 ] && VIDS=("${p01[@]}")
if [ "${#VIDS[@]}" -gt 0 ]; then
  VBASE="$SRC"
  [ "${#VIDS[@]}" -gt "$NSHOTS" ] && VIDS=("${VIDS[@]:0:$NSHOTS}")   # качаем не больше, чем нужно кадров
  echo "Видео из «Исходники» (${#VIDS[@]}): ${VIDS[*]}"
else
  VBASE="$REFS"; VIDS=("$FALLBACK_VIDEO")
  echo "В «Исходники» видео нет — запасной вариант: Референсы/$FALLBACK_VIDEO"
fi
VFILES=(); VDURS=()
for i in "${!VIDS[@]}"; do
  f="$TMP/src_$i.${VIDS[$i]##*.}"
  rclone copyto "$VBASE/${VIDS[$i]}" "$f"
  VFILES+=("$f"); VDURS+=("$(dur "$f")")
done

# Нарезка: кадр k = файл (k mod N), смещение растёт по кругу внутри файла.
# Pillarbox/letterbox в 1920x1080, простое масштабирование, без кропа, единый FPS, без исходного звука.
VF="scale=1920:1080:force_original_aspect_ratio=decrease,pad=1920:1080:(ow-iw)/2:(oh-ih)/2:black,setsar=1,fps=${FPS}"
N="${#VFILES[@]}"; : > "$TMP/list.txt"
for ((k=0; k<NSHOTS; k++)); do
  i=$((k % N)); f="${VFILES[$i]}"; fd="${VDURS[$i]}"
  read -r ss len < <(awk -v fd="$fd" -v s="$SHOT_SEC" -v r=$((k / N)) 'BEGIN{
      len=(fd<s)?fd:s; room=fd-len; ss=(room>0)?(r*s)%room:0; printf "%.3f %.3f\n", ss, len }')
  echo "  кадр $((k+1))/$NSHOTS: $(basename "$f") с ${ss} с, ${len} с"
  flock /tmp/render.lock ffmpeg -hide_banner -loglevel error -y -ss "$ss" -t "$len" -i "$f" -an \
    -vf "$VF" -c:v libx264 -preset medium -crf 18 -pix_fmt yuv420p "$TMP/shot_$k.mp4"
  echo "file 'shot_$k.mp4'" >> "$TMP/list.txt"
done

# --- 4. Микс и рендер -------------------------------------------------------
log "4. Микс −14 LUFS (пик ≤ −1 dBTP) и рендер $OUT_NAME"
loudnorm2 "$TMP/voice16.wav" "$TMP/mix14.wav" -14 -1.5
flock /tmp/render.lock ffmpeg -hide_banner -loglevel error -y \
  -f concat -safe 0 -i "$TMP/list.txt" -i "$TMP/mix14.wav" \
  -filter_complex "[0:v]tpad=stop_mode=clone:stop_duration=${SHOT_SEC},trim=duration=${DUR},setpts=PTS-STARTPTS[v]" \
  -map "[v]" -map 1:a -t "$DUR" -sn \
  -c:v libx264 -preset medium -crf 18 -pix_fmt yuv420p -r "$FPS" \
  -c:a aac -b:a 192k -ar 48000 -movflags +faststart "$OUT"

# --- 5. Проверка ------------------------------------------------------------
log "5. Проверка"
fail=0
OUT_DUR="$(dur "$OUT")"
echo "Длительность ролика: ${OUT_DUR} с (голос ${DUR} с)"
awk -v a="$OUT_DUR" -v b="$DUR" 'BEGIN{d=a-b; if(d<0)d=-d; exit !(d<=0.15)}' \
  && echo "  ✓ видео совпадает с голосом" || { echo "  ✗ длительность видео не совпадает с голосом"; fail=1; }

SUBS="$(ffprobe -v error -select_streams s -show_entries stream=index -of csv=p=0 "$OUT")"
[ -z "$SUBS" ] && echo "  ✓ дорожек субтитров нет" || { echo "  ✗ есть дорожка субтитров"; fail=1; }
echo "  (вшитые в картинку субтитры автоматически не определить — проверить глазами)"

LOUD="$(ffmpeg -hide_banner -nostats -i "$OUT" -af ebur128=peak=true -f null - 2>&1)"
I="$(printf '%s\n' "$LOUD" | awk '/Integrated loudness:/{f=1} f&&/I:/{print $2; exit}')"
TP="$(printf '%s\n' "$LOUD" | awk '/True peak:/{f=1} f&&/Peak:/{print $2; exit}')"
echo "Громкость: ${I} LUFS, true peak: ${TP} dBTP"
awk -v i="$I" 'BEGIN{exit !(i>=-15 && i<=-13)}' && echo "  ✓ микс −14 ±1 LUFS" \
  || { echo "  ✗ микс вне −14 ±1 LUFS"; fail=1; }
awk -v p="$TP" 'BEGIN{exit !(p<=-1.0)}' && echo "  ✓ пик ≤ −1 dBTP" \
  || { echo "  ✗ пик выше −1 dBTP"; fail=1; }

ffmpeg -hide_banner -loglevel error -y -i "$OUT" -vn -ac 1 -ar 16000 "$TMP/check16k.wav"
run_engine() {  # текст -> $TMP/transcript.txt, stderr -> $TMP/asr.err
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
  echo "  ⚠ ПРЕДУПРЕЖДЕНИЕ: нет рабочего движка распознавания — проверка речи пропущена, ролик всё равно будет загружен." >&2
else
  TEXT="$(tr -s '[:space:]' ' ' < "$TMP/transcript.txt" 2>/dev/null || true)"
  echo "Распознано ($ASR_USED): «${TEXT# }»"
  if [ -z "${TEXT// /}" ]; then echo "  ✗ речь не распознана"; fail=1
  else
    echo "  ✓ речь распознана"
    if [ -n "$PY" ] && [ "$TEST" = 0 ]; then
      SIM="$("$PY" - "$TMP/part01.txt" "$TMP/transcript.txt" <<'PY'
import sys, re, difflib
w = lambda p: re.findall(r"[a-z0-9']+", open(p).read().lower())
print(round(difflib.SequenceMatcher(None, w(sys.argv[1]), w(sys.argv[2])).ratio() * 100))
PY
)"
      echo "  Совпадение с текстом part01: ${SIM}%"
      [ "$SIM" -ge 80 ] || echo "  ⚠ совпадение ниже 80% — послушайте голос (предупреждение, не ошибка)" >&2
    fi
  fi
fi

[ "$fail" -eq 0 ] || die "проверка не пройдена — в «Готовые» ничего не загружено"

# --- 6. Загрузка ------------------------------------------------------------
log "6. Загружаю в «Готовые/$OUT_NAME»"
rclone copyto "$OUT" "$DEST/$OUT_NAME"
rclone lsl "$DEST/$OUT_NAME"
log "Готово. claude-work/tmp будет удалена."
