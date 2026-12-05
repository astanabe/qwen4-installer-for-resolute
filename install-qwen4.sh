#!/bin/bash
# Qwen4 installer for Ubuntu 26.04 LTS (Resolute Raccoon), x86_64, Server or Desktop.
#
#   bash install-qwen4.sh [options]     install or update in place
#   bash install-qwen4.sh --uninstall   uninstall
#
# Sets up llama.cpp's llama-server with a Qwen4-35B-A3B GGUF quantization as the systemd
# service qwen4.service, and an nginx site in front of it.  llama-server provides the chat
# page, the OpenAI-compatible API and the Anthropic-compatible API; it listens on a UNIX
# socket only, and nginx is the only part that other hosts can reach.
#
# See README.md or --help for the options.

set -euo pipefail
umask 022

readonly QWEN4INS_APP_NAME="qwen4"
readonly QWEN4INS_CONF_DIR="/etc/$QWEN4INS_APP_NAME"
readonly QWEN4INS_CONF_FILE="$QWEN4INS_CONF_DIR/install.conf"
readonly QWEN4INS_ENV_FILE="$QWEN4INS_CONF_DIR/llama-server.env"
readonly QWEN4INS_NGINX_KEY_FILE="$QWEN4INS_CONF_DIR/nginx-key.conf"
readonly QWEN4INS_UNIT="$QWEN4INS_APP_NAME.service"
readonly QWEN4INS_UNIT_DIR="/etc/systemd/system"
readonly QWEN4INS_NGINX_SITE="/etc/nginx/sites-available/$QWEN4INS_APP_NAME"
readonly QWEN4INS_NGINX_LINK="/etc/nginx/sites-enabled/$QWEN4INS_APP_NAME"
# llama-server listens on this UNIX socket only, not on a TCP port: nginx and the unit's
# own /health check connect to it.
readonly QWEN4INS_RUN_DIR="/run/$QWEN4INS_APP_NAME-llama"
readonly QWEN4INS_SOCKET="$QWEN4INS_RUN_DIR/llama.sock"
readonly QWEN4INS_MARKER=".$QWEN4INS_APP_NAME-installation"
readonly QWEN4INS_MODEL_ALIAS="qwen4"
# The units of deepseek-maya-installer-for-resolute, glm-maya-installer-for-resolute and
# qwen-strata-installer-for-resolute: never run together with this service.
readonly QWEN4INS_EXCLUSIVE_UNITS="deepseek-maya.service glm-maya.service qwen-strata.service"
# The llama-server unit of plamo-3-translate-installer-for-resolute: this service is started
# after it (it is "activating" until its model is loaded).
readonly QWEN4INS_PLAMO_UNIT="plamo-3-translate-llama.service"

readonly QWEN4INS_LLAMA_TAG="b13007"
readonly QWEN4INS_LLAMA_BASE_URL="https://github.com/ggml-org/llama.cpp/releases/download/$QWEN4INS_LLAMA_TAG"

# Prebuilt llama.cpp archives: "<file> <sha256> <size>", one per line.
declare -A QWEN4INS_LLAMA_ASSETS=(
  [cpu]="llama-b13007-bin-ubuntu-x64.tar.gz c6b8e8aae5298804cb811eee195a4424464351ad2fa172eecf504a0da86fd7f1 23787952"
  [vulkan]="llama-b13007-bin-ubuntu-vulkan-x64.tar.gz 4370a434692765106f6be3f57992286e4193bd868c282ee99e82a6b2c7275379 36524330"
  [cuda12]="llama-b13007-bin-ubuntu-cuda-12.8-x64.tar.gz 491c46237f3cb12574516cf42ec2ca99a927a5fa3e0be3ea1bfca5269b948ac7 229920444
cudart-llama-b13007-bin-ubuntu-cuda-12.8-x64.tar.gz 79ec0a44829fa40ab885f6738d3e5ce7b51498715aa694043c457bd99cb1372a 594379618"
  [cuda13]="llama-b13007-bin-ubuntu-cuda-13.5-x64.tar.gz 20443c109e2a6e966c44e4ee0b364fd2a163b6f57b5d4bec1251ea0bb2c1ddd4 233857736
cudart-llama-b13007-bin-ubuntu-cuda-13.5-x64.tar.gz b157b80db86305720d3fe476aa610a0d131576ef608cc1e6cf53a40a6f968430 444079052"
  [rocm]="llama-b13007-bin-ubuntu-rocm-10.0-x64.tar.gz 9dbe5e12591a8af57287aae9af45e107f5e9ad308a0478edc6a3f069fd8d5376 306057639"
)
declare -A QWEN4INS_BACKEND_DESC=(
  [cpu]="CPU only"
  [vulkan]="Vulkan (AMD / Intel / NVIDIA GPUs)"
  [cuda12]="CUDA 12.8 (NVIDIA, driver 570 or later)"
  [cuda13]="CUDA 13.5 (NVIDIA, driver 580 or later, compute capability 7.5 or higher)"
  [rocm]="ROCm (AMD GPUs supported by ROCm; experimental)"
)
readonly QWEN4INS_BACKENDS="cpu vulkan cuda12 cuda13 rocm"
# python3 is needed to list the Vulkan devices (vulkan_devices).
declare -A QWEN4INS_BACKEND_PACKAGES=(
  [cpu]=""
  [vulkan]="libvulkan1 mesa-vulkan-drivers python3"
  [cuda12]=""
  [cuda13]=""
  [rocm]="libhipblas3 librocblas5 libamdhip64-7"
)
readonly QWEN4INS_BASE_PACKAGES="nginx-full curl ca-certificates iproute2 libgomp1 libssl3t64 libzstd1 zlib1g"
# CUDA 13 dropped the GPUs below this compute capability (times ten).
readonly QWEN4INS_CUDA13_MIN_CAP=75

# Hugging Face repository and revision (pinned) of the GGUF files.
readonly QWEN4INS_MODELS="35b-a3b"
readonly QWEN4INS_MODEL_NAME="Qwen4-35B-A3B"
readonly QWEN4INS_HF_REPO="unsloth/Qwen4-35B-A3B-GGUF"
readonly QWEN4INS_HF_REVISION="85a51187d937d87d799be9a10fa30732ee31432c"
readonly QWEN4INS_HF_BASE_URL="https://huggingface.co/$QWEN4INS_HF_REPO/resolve/$QWEN4INS_HF_REVISION"
# Quantizations: "<engram table type> <sha256> <size>" of the first GGUF file (BF16: of the
# first two).  The files are <quant>/Qwen4-35B-A3B-<quant>-0000N-of-0000M.gguf; the last
# one holds only the engram table and is listed in QWEN4INS_TABLE.
declare -A QWEN4INS_QUANT=(
  [UD-IQ1_S]="IQ4_NL 83f6df72874c45d9340bb44a4de493a20484422035cb1c9b25cbf36d807a9a96 9752076384"
  [UD-IQ1_M]="IQ4_NL 0e9808d380980e82a8bee74e3c5df7d009b0c2534d9649f277a6cb22d1e3a7bf 10825818208"
  [UD-IQ2_XXS]="IQ4_NL 514843cfeff9b3d621db01b91ede4607b8796b2a3ad84a22120914bbc1cfa295 11876524128"
  [UD-IQ2_XS]="IQ4_NL cce1a248ac223b741c02c8acb73d50686ce45b9fd2f6ee803a97900217272569 12954108000"
  [UD-IQ2_S]="IQ4_NL 532ceb5d5b32f90d3a75abc52d574440c1eef7bc4b8c32449e26bd33865157fc 14020075616"
  [UD-IQ2_M]="IQ4_NL 01099c649b59bf60a5560403b198c0b95267fa631393d108e8ad2580b130be38 15092736096"
  [UD-Q2_K_XL]="IQ4_NL 3f2281d1735242bfc7d44d28f151e54a3b3d963c2796b320a2621eca7ef0f75a 16161538144"
  [UD-IQ3_XXS]="IQ4_NL 5dd9d1b30830d9573649aa1d2d2e5a6533e2f6c8eba27bd6e042c6a2adb50ecb 17214963808"
  [UD-IQ3_S]="IQ4_NL 63ad2e3c3a7c34cc35d68f94e57a9de3b809831f869510fc2a31663874f21f74 18288935008"
  [UD-Q3_K_XL]="IQ4_NL 3ecae346a732f093669d01389afa4f2c3a2cf5cc0642a4fc58e4cc2733050967 19360743520"
  [UD-IQ4_XS]="IQ4_NL 513d029c8c267ee07c9d6742dd9958629bb73d4046604524ce3a6734b813120c 20516282464"
  [UD-IQ4_NL]="IQ4_NL 0a424f33976fab7bd827b2234482eb53e1b330bda3fc8a9c2d0fdb0c8c67c71b 21581766752"
  [UD-Q4_K_S]="IQ4_NL 2c7ff82385a3c49321cc38c45f9f69b637d896237ee9d8111c3dbe7b6c5e79df 22655508576"
  [UD-Q4_K_M]="IQ4_NL e726deb276e49404c7f4c9f9b095755f658504fc7a2debd81c23f50be45f7d76 23664328800"
  [UD-Q4_K_XL]="IQ4_NL c70ce391c1a6bb464837e52c5c5648292cb48b7ab38fb01b2238ed0676b97cb8 24719106144"
  [UD-Q5_K_S]="Q5_1 391a4f7bd7ed026dd346092b8f7270d653ac6356c347c3179540bc75be68288f 25898205792"
  [UD-Q5_K_M]="Q5_1 413a0f1842e227860408ab126e40f484a9651b46710dc0d08f4383e8c5112d6e 27017822816"
  [UD-Q5_K_XL]="Q5_1 763bd7a23d043d632ed6b98554fd29d9dfd9d2e89634c6bb805ddf1a3a4c954a 27838636640"
  [UD-Q6_K]="Q8_0 51a62faf719e54096d462a20aa7cb8061213bc5a875c6ba59697461ad3cf52f4 29186981984"
  [UD-Q6_K_XL]="Q8_0 078773c03d4bbedf5461189204de507bb064c3b6e4cfab6b5b3a24a6d53e7b8d 30450999392"
  [Q8_0]="Q8_0 f39d36937454185d1b29cd90efba3a00ab83ff99e21dccd63df153948a8909f8 38232743776"
  [UD-Q8_K_XL]="Q8_0 fd55f4db710a8b485d1cbc9fdf251e3e66291c23b97c7215cd97f327687fa9c7 40530169952"
  [BF16]="BF16 395c2816afa6350a6ad980d892c562912962d59c3057bde68c186536ead23bf1 36113704416 9a246475f213489e57de82cea4838838f71d82c18dd084ac237107172d21d61f 35736365888"
)
# Engram table files (the last GGUF file of a quantization), by table type: "<sha256> <size>".
# The file is the same for all quantizations with the same table type.
declare -A QWEN4INS_TABLE=(
  [IQ4_NL]="419b93856e79a6f2338160d98d3b6b75042c57786af92c3010405b7b808dc4b4 11520258240"
  [Q5_1]="936673997e4764f046df6db5b59875c26b2b7cd0dfeb4e369458b02bb9c2f25e 15360344256"
  [Q8_0]="537fac733dd303202d4d13e517fd27eb0726b4e6452a45ae6540fa5db067ba0e 21760487616"
  [BF16]="44bd68cdb9d018921156a0f8616163ca89876c37f61152f8ecb88f6496d11dc9 40960917696"
)
readonly QWEN4INS_QUANTS="UD-IQ1_S UD-IQ1_M UD-IQ2_XXS UD-IQ2_XS UD-IQ2_S UD-IQ2_M UD-Q2_K_XL UD-IQ3_XXS UD-IQ3_S UD-Q3_K_XL UD-IQ4_XS UD-IQ4_NL UD-Q4_K_S UD-Q4_K_M UD-Q4_K_XL UD-Q5_K_S UD-Q5_K_M UD-Q5_K_XL UD-Q6_K UD-Q6_K_XL Q8_0 UD-Q8_K_XL BF16"
# Quantizations that sometimes loop: Unsloth recommends --min-p 0.01 --presence-penalty 1.5.
readonly QWEN4INS_LOOPING_QUANTS="UD-IQ1_S UD-IQ1_M UD-IQ2_XXS"
# Vision projector: "<file> <sha256> <size>".
readonly QWEN4INS_MMPROJ="mmproj-BF16.gguf db3ccef727493272bd338ca87a3e186caaf5fe442118de1c561f7e07ac15a70e 902822144"
# Trained context length of Qwen4-35B-A3B (GGUF qwen4exp.context_length).
readonly QWEN4INS_NATIVE_CTX=1048576
readonly QWEN4INS_MIN_CTX=1024
# With --ctx-size auto, llama-server (--fit) may reduce the context down to this size
# (--fit-ctx) before it keeps layers in RAM.  Its own floor, 4096, is what every machine
# whose GPU cannot hold the whole model would get.
readonly QWEN4INS_FIT_CTX=262144
# finish warns about a context smaller than this.
readonly QWEN4INS_SMALL_CTX=131072
readonly QWEN4INS_KV_TYPES="f32 f16 bf16 q8_0 q5_1 q5_0 q4_1 q4_0 iq4_nl"
# Seconds to wait for llama-server to load the model.
readonly QWEN4INS_HEALTH_TIMEOUT=1800
# Disk space needed besides the GGUF files (llama.cpp archives and extracted files), and
# memory needed besides the weights (bytes).
readonly QWEN4INS_EXTRA_DISK=$((3 * 1000 * 1000 * 1000))
readonly QWEN4INS_EXTRA_MEM=$((2 * 1000 * 1000 * 1000))

# Settings: KEY -> default.  Values come from options > environment > install.conf > default.
# GPUS: empty = choose one GPU automatically (see gpu_ranked).
readonly QWEN4INS_KEYS="DESTDIR USER MODEL QUANT BACKEND GPUS CTX_SIZE WEB_PORT INTERFACES WEB_API_KEY KV MTP VISION"
declare -A QWEN4INS_DEFAULT=(
  [DESTDIR]=/opt/qwen4 [USER]=qwen4 [MODEL]=35b-a3b [QUANT]=UD-Q4_K_XL [BACKEND]=""
  [GPUS]="" [CTX_SIZE]=auto [WEB_PORT]=8080 [INTERFACES]=all [WEB_API_KEY]=no
  [KV]=f16 [MTP]=no [VISION]=no
)
declare -A QWEN4INS_ARG=() QWEN4INS_VAL=() QWEN4INS_SAVED=() QWEN4INS_FROM_USER=()
QWEN4INS_ACTION=install
QWEN4INS_ASSUME_YES=no
QWEN4INS_OPEN_PORTS=""   # yes/no: open the port in ufw; empty: ask when ufw is active
QWEN4INS_INTERACTIVE=no
[[ -t 0 ]] && QWEN4INS_INTERACTIVE=yes
QWEN4INS_UFW_RULES=""    # ufw rules added by the installer: PORT (any interface) or PORT@INTERFACE
QWEN4INS_API_KEY=""      # set by write_key_files
QWEN4INS_NGINX_GROUP="www-data"  # group of the nginx workers; set by detect_nginx_group
QWEN4INS_N_CTX=""
QWEN4INS_N_SLOTS=""
QWEN4INS_GPU_LINES=""    # "using device ..." lines of llama-server; set by probe_gpus

# ---------------------------------------------------------------- utilities

info()  { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
warn()  { printf '\033[1;33mWarning:\033[0m %s\n' "$*" >&2; }
die()   { printf '\033[1;31mError:\033[0m %s\n' "$*" >&2; exit 1; }

usage() {
  cat <<EOF
Usage:
  sudo bash $(basename "$0") [options]     install, or update in place
  sudo bash $(basename "$0") --uninstall   uninstall

Installs llama.cpp's llama-server ($QWEN4INS_LLAMA_TAG) with $QWEN4INS_MODEL_NAME as the systemd
service $QWEN4INS_UNIT behind nginx: chat page, OpenAI-compatible API and
Anthropic-compatible API on one port.
Values that are not given are asked interactively; when standard input is
not a terminal, defaults are used.  Re-running updates the installation.

Options asked interactively when not given (environment variable in brackets):
  --destdir DIR            install directory and home of the service user
                           [QWEN4_DESTDIR] (default ${QWEN4INS_DEFAULT[DESTDIR]})
  --user NAME              service user [QWEN4_USER] (default ${QWEN4INS_DEFAULT[USER]})
  --quant TYPE             UD-IQ1_S, UD-IQ1_M, UD-IQ2_XXS, UD-IQ2_XS, UD-IQ2_S,
                           UD-IQ2_M, UD-Q2_K_XL, UD-IQ3_XXS, UD-IQ3_S, UD-Q3_K_XL,
                           UD-IQ4_XS, UD-IQ4_NL, UD-Q4_K_S, UD-Q4_K_M, UD-Q4_K_XL,
                           UD-Q5_K_S, UD-Q5_K_M, UD-Q5_K_XL, UD-Q6_K, UD-Q6_K_XL,
                           Q8_0, UD-Q8_K_XL or BF16 [QWEN4_QUANT]
                           (default ${QWEN4INS_DEFAULT[QUANT]})
  --backend NAME           cpu, vulkan, cuda12, cuda13 or rocm [QWEN4_BACKEND]
                           (default: suggested from the detected GPU)
  --gpus PCI[,PCI...]|all  GPUs used by llama-server, by PCI address such as
                           0000:03:00.0 [QWEN4_GPUS] (default: one GPU, the one
                           with the most free memory; asked when the backend
                           sees two or more)
  --ctx-size N|auto        context size in tokens, $QWEN4INS_MIN_CTX-$QWEN4INS_NATIVE_CTX [QWEN4_CTX_SIZE]
                           (default auto: the model maximum $QWEN4INS_NATIVE_CTX, reduced by
                           llama.cpp down to $QWEN4INS_FIT_CTX to fit the memory)
  --web-port PORT          web server (nginx) port [QWEN4_WEB_PORT] (default ${QWEN4INS_DEFAULT[WEB_PORT]};
                           when the port is in use, another one is asked for)
  --interfaces all|IF[,IF...]
                           network interfaces on which the web server accepts
                           connections from other hosts [QWEN4_INTERFACES] (default
                           all; asked when two or more interfaces have addresses);
                           127.0.0.1 always works
  --web-api-key            require the API key for the web chat page
  --no-web-api-key         do not require it (default) [QWEN4_WEB_API_KEY=yes|no]
                           Coding agents and all other clients always need the
                           API key.
  --open-ports             open the web server port in ufw when ufw is active
  --no-open-ports          do not open the port in ufw [QWEN4_OPEN_PORTS=yes|no]
                           (default: ask when ufw is active)

Options that are never asked:
  --model NAME             model [QWEN4_MODEL] (default and only choice: ${QWEN4INS_DEFAULT[MODEL]})
  --kv TYPE                KV cache data type: f32, f16, bf16, q8_0, q5_1, q5_0,
                           q4_1, q4_0 or iq4_nl [QWEN4_KV] (default ${QWEN4INS_DEFAULT[KV]})
  --mtp                    speculative decoding with the MTP head of the model
  --no-mtp                 no speculative decoding (default) [QWEN4_MTP=yes|no]
  --vision                 download the vision projector and accept pictures
  --no-vision              text only (default) [QWEN4_VISION=yes|no]

Actions:
  --yes                    answer yes to warnings, opening ufw ports and uninstalling
  --uninstall              uninstall
  -h, --help               show this help
EOF
}

yesno() {  # normalize yes/no; prints "yes", "no" or nothing
  case "${1,,}" in
    y|yes|true|1|on) echo yes ;;
    n|no|false|0|off) echo no ;;
  esac
}

trim() {  # print $1 without leading and trailing whitespace
  local QWEN4INS_s=$1
  QWEN4INS_s="${QWEN4INS_s#"${QWEN4INS_s%%[![:space:]]*}"}"
  QWEN4INS_s="${QWEN4INS_s%"${QWEN4INS_s##*[![:space:]]}"}"
  printf '%s' "$QWEN4INS_s"
}

# ask_yn "question" y|n -> returns 0 for yes.  Invalid input is asked again.
ask_yn() {
  local QWEN4INS_answer QWEN4INS_hint="[y/N]"
  [[ $2 != y ]] || QWEN4INS_hint="[Y/n]"
  while :; do
    read -r -p "$1 $QWEN4INS_hint " QWEN4INS_answer || die "no input"
    QWEN4INS_answer=$(trim "$QWEN4INS_answer")
    [[ -n $QWEN4INS_answer ]] || QWEN4INS_answer=$2
    case $(yesno "$QWEN4INS_answer") in
      yes) return 0 ;;
      no) return 1 ;;
    esac
    warn "answer yes or no"
  done
}

# confirm "question" -> returns 0 for yes.  --yes answers yes; non-interactive answers no.
confirm() {
  [[ $QWEN4INS_ASSUME_YES == yes ]] && return 0
  [[ $QWEN4INS_INTERACTIVE == yes ]] || return 1
  ask_yn "$1" n
}

# Warn about a problem and ask whether to continue.
warn_continue() {
  warn "$1"
  confirm "Continue anyway?" || die "aborted (use --yes to continue despite warnings)"
}

ask() {  # ask KEY "prompt" [extra help]: sets VAL[KEY] unless given by option/env
  local QWEN4INS_key=$1 QWEN4INS_prompt=$2 QWEN4INS_answer
  [[ -n ${QWEN4INS_FROM_USER[$QWEN4INS_key]:-} || $QWEN4INS_INTERACTIVE != yes ]] && return 0
  [[ -n ${3:-} ]] && printf '%s\n' "$3"
  read -r -p "$QWEN4INS_prompt [${QWEN4INS_VAL[$QWEN4INS_key]}]: " QWEN4INS_answer || die "no input"
  QWEN4INS_answer=$(trim "$QWEN4INS_answer")
  [[ -n $QWEN4INS_answer ]] && QWEN4INS_VAL[$QWEN4INS_key]=$QWEN4INS_answer
  return 0
}

ask_bool() {  # ask_bool KEY "question": sets VAL[KEY] to yes/no unless given by option/env
  local QWEN4INS_key=$1 QWEN4INS_default=n
  [[ -n ${QWEN4INS_FROM_USER[$QWEN4INS_key]:-} || $QWEN4INS_INTERACTIVE != yes ]] && return 0
  [[ ${QWEN4INS_VAL[$QWEN4INS_key]} != yes ]] || QWEN4INS_default=y
  if ask_yn "$2" "$QWEN4INS_default"; then
    QWEN4INS_VAL[$QWEN4INS_key]=yes
  else
    QWEN4INS_VAL[$QWEN4INS_key]=no
  fi
}

ctx_label() {
  if [[ ${QWEN4INS_VAL[CTX_SIZE]} == auto ]]; then
    echo "auto (up to $QWEN4INS_NATIVE_CTX, reduced down to $QWEN4INS_FIT_CTX to fit the memory)"
  else
    echo "${QWEN4INS_VAL[CTX_SIZE]} tokens"
  fi
}

human() { numfmt --to=iec --suffix=B "$1"; }

# gb BYTES: print a size in GB (10^9 bytes) with one decimal, as in the README.
gb() {
  local QWEN4INS_t=$((($1 + 50000000) / 100000000))
  echo "$((QWEN4INS_t / 10)).$((QWEN4INS_t % 10)) GB"
}

sha256_of() { sha256sum "$1" | cut -d' ' -f1; }

service_exists() { [[ -f $QWEN4INS_UNIT_DIR/$1 ]]; }

# quant_table QUANT: print the engram table type of a quantization.
quant_table() { echo "${QWEN4INS_QUANT[$1]%% *}"; }

# quant_size QUANT weights|table|download: print a size in bytes.
quant_size() {
  local QWEN4INS_f QWEN4INS_n QWEN4INS_sum=0 QWEN4INS_tsize
  read -r -a QWEN4INS_f <<<"${QWEN4INS_QUANT[$1]}"
  for ((QWEN4INS_n = 2; QWEN4INS_n < ${#QWEN4INS_f[@]}; QWEN4INS_n += 2)); do
    QWEN4INS_sum=$((QWEN4INS_sum + QWEN4INS_f[QWEN4INS_n]))
  done
  read -r _ QWEN4INS_tsize <<<"${QWEN4INS_TABLE[${QWEN4INS_f[0]}]}"
  case $2 in
    weights) echo "$QWEN4INS_sum" ;;
    table) echo "$QWEN4INS_tsize" ;;
    *) echo $((QWEN4INS_sum + QWEN4INS_tsize)) ;;
  esac
}

# model_files [QUANT]: print "<path under models/> <sha256> <size> <weights|table>" for
# each GGUF file of a quantization, in order.  llama-server is given the first one and
# finds the others next to it.
model_files() {
  local QWEN4INS_q=${1:-${QWEN4INS_VAL[QUANT]}} QWEN4INS_f QWEN4INS_n QWEN4INS_i=0 QWEN4INS_count
  read -r -a QWEN4INS_f <<<"${QWEN4INS_QUANT[$QWEN4INS_q]}"
  QWEN4INS_count=$(((${#QWEN4INS_f[@]} - 1) / 2 + 1))
  for ((QWEN4INS_n = 1; QWEN4INS_n < ${#QWEN4INS_f[@]}; QWEN4INS_n += 2)); do
    QWEN4INS_i=$((QWEN4INS_i + 1))
    printf '%s/%s-%s-%05d-of-%05d.gguf %s %s weights\n' "$QWEN4INS_q" "$QWEN4INS_MODEL_NAME" "$QWEN4INS_q" \
      "$QWEN4INS_i" "$QWEN4INS_count" "${QWEN4INS_f[$QWEN4INS_n]}" "${QWEN4INS_f[$((QWEN4INS_n + 1))]}"
  done
  printf '%s/%s-%s-%05d-of-%05d.gguf %s table\n' "$QWEN4INS_q" "$QWEN4INS_MODEL_NAME" "$QWEN4INS_q" \
    "$QWEN4INS_count" "$QWEN4INS_count" "${QWEN4INS_TABLE[${QWEN4INS_f[0]}]}"
}

# first_gguf [QUANT]: print the path under models/ of the file given to llama-server.
first_gguf() { model_files "${1:-}" | sed -n '1{s/ .*//p}'; }

# table_donor PATH SIZE: print the engram table file of another quantization that could
# take the place of the missing table file PATH (a path under models/): same table type
# and the same size.  The checksum is verified after linking.
table_donor() {
  local QWEN4INS_dir="${QWEN4INS_VAL[DESTDIR]}/models" QWEN4INS_q=${1%%/*} QWEN4INS_other QWEN4INS_src
  for QWEN4INS_other in $QWEN4INS_QUANTS; do
    [[ $QWEN4INS_other != "$QWEN4INS_q" && $(quant_table "$QWEN4INS_other") == "$(quant_table "$QWEN4INS_q")" ]] || continue
    QWEN4INS_src="$QWEN4INS_dir/$(model_files "$QWEN4INS_other" | awk '$4 == "table" {print $1}')"
    if [[ -f $QWEN4INS_src && $(stat -c %s "$QWEN4INS_src") == "$2" ]]; then
      echo "$QWEN4INS_src"
      return 0
    fi
  done
  return 0
}

# ------------------------------------------------------------------ options

parse_args() {
  local QWEN4INS_opt QWEN4INS_key
  while (($#)); do
    QWEN4INS_opt=$1
    case $QWEN4INS_opt in
      --destdir|--user|--model|--quant|--backend|--gpus|--ctx-size|--web-port|--interfaces|--kv)
        (($# >= 2)) || die "$QWEN4INS_opt requires a value"
        QWEN4INS_key=${QWEN4INS_opt#--}; QWEN4INS_key=${QWEN4INS_key//-/_}; QWEN4INS_key=${QWEN4INS_key^^}
        QWEN4INS_ARG[$QWEN4INS_key]=$2; shift 2 ;;
      --destdir=*|--user=*|--model=*|--quant=*|--backend=*|--gpus=*|--ctx-size=*|--web-port=*|--interfaces=*|--kv=*)
        QWEN4INS_key=${QWEN4INS_opt%%=*}; QWEN4INS_key=${QWEN4INS_key#--}; QWEN4INS_key=${QWEN4INS_key//-/_}; QWEN4INS_key=${QWEN4INS_key^^}
        QWEN4INS_ARG[$QWEN4INS_key]=${QWEN4INS_opt#*=}; shift ;;
      --web-api-key) QWEN4INS_ARG[WEB_API_KEY]=yes; shift ;;
      --no-web-api-key) QWEN4INS_ARG[WEB_API_KEY]=no; shift ;;
      --mtp) QWEN4INS_ARG[MTP]=yes; shift ;;
      --no-mtp) QWEN4INS_ARG[MTP]=no; shift ;;
      --vision) QWEN4INS_ARG[VISION]=yes; shift ;;
      --no-vision) QWEN4INS_ARG[VISION]=no; shift ;;
      --open-ports) QWEN4INS_OPEN_PORTS=yes; shift ;;
      --no-open-ports) QWEN4INS_OPEN_PORTS=no; shift ;;
      --yes|-y) QWEN4INS_ASSUME_YES=yes; shift ;;
      --uninstall) QWEN4INS_ACTION=uninstall; shift ;;
      -h|--help) usage; exit 0 ;;
      *) usage >&2; die "unknown option: $QWEN4INS_opt" ;;
    esac
  done
}

# install.conf is parsed, never sourced.
load_saved_config() {
  local QWEN4INS_line QWEN4INS_key QWEN4INS_value
  [[ -f $QWEN4INS_CONF_FILE ]] || return 0
  while IFS= read -r QWEN4INS_line || [[ -n $QWEN4INS_line ]]; do
    [[ $QWEN4INS_line =~ ^([A-Z_]+)=(.*)$ ]] || continue
    QWEN4INS_key=${BASH_REMATCH[1]}; QWEN4INS_value=${BASH_REMATCH[2]}
    QWEN4INS_value=${QWEN4INS_value#\'}; QWEN4INS_value=${QWEN4INS_value%\'}
    QWEN4INS_SAVED[$QWEN4INS_key]=$QWEN4INS_value
  done < "$QWEN4INS_CONF_FILE"
}

# Merge options > environment > install.conf > default into VAL.
resolve_values() {
  local QWEN4INS_key QWEN4INS_env QWEN4INS_b
  for QWEN4INS_key in $QWEN4INS_KEYS; do
    QWEN4INS_env="QWEN4_$QWEN4INS_key"
    if [[ -n ${QWEN4INS_ARG[$QWEN4INS_key]:-} ]]; then
      QWEN4INS_VAL[$QWEN4INS_key]=${QWEN4INS_ARG[$QWEN4INS_key]}; QWEN4INS_FROM_USER[$QWEN4INS_key]=1
    elif [[ -n ${!QWEN4INS_env:-} ]]; then
      QWEN4INS_VAL[$QWEN4INS_key]=${!QWEN4INS_env}; QWEN4INS_FROM_USER[$QWEN4INS_key]=1
    elif [[ -n ${QWEN4INS_SAVED[$QWEN4INS_key]:-} ]]; then
      QWEN4INS_VAL[$QWEN4INS_key]=${QWEN4INS_SAVED[$QWEN4INS_key]}
    else
      QWEN4INS_VAL[$QWEN4INS_key]=${QWEN4INS_DEFAULT[$QWEN4INS_key]}
    fi
  done
  if [[ -z $QWEN4INS_OPEN_PORTS && -n ${QWEN4_OPEN_PORTS:-} ]]; then
    QWEN4INS_OPEN_PORTS=$(yesno "$QWEN4_OPEN_PORTS")
    [[ -n $QWEN4INS_OPEN_PORTS ]] || die "invalid value for QWEN4_OPEN_PORTS: $QWEN4_OPEN_PORTS (use yes or no)"
  fi
  for QWEN4INS_key in WEB_API_KEY MTP VISION; do
    QWEN4INS_b=$(yesno "${QWEN4INS_VAL[$QWEN4INS_key]}")
    [[ -n $QWEN4INS_b ]] || die "invalid value for QWEN4_$QWEN4INS_key: ${QWEN4INS_VAL[$QWEN4INS_key]} (use yes or no)"
    QWEN4INS_VAL[$QWEN4INS_key]=$QWEN4INS_b
  done
  if [[ -z ${QWEN4INS_VAL[BACKEND]} ]]; then
    QWEN4INS_VAL[BACKEND]=$(detect_gpu)
  fi
  return 0
}

# --------------------------------------------------------------- detection

# Print the NVIDIA driver major version, or nothing if nvidia-smi does not work.
nvidia_driver_major() {
  local QWEN4INS_v
  command -v nvidia-smi >/dev/null 2>&1 || return 0
  QWEN4INS_v=$(nvidia-smi --query-gpu=driver_version --format=csv,noheader 2>/dev/null) || return 0
  QWEN4INS_v=${QWEN4INS_v%%$'\n'*}
  [[ $QWEN4INS_v =~ ^([0-9]+) ]] && echo "${BASH_REMATCH[1]}"
  return 0
}

# Print "PCI address<TAB>compute capability times ten" (61 for 6.1) for each NVIDIA GPU;
# nothing if nvidia-smi does not work or does not know the capability.
nvidia_compute_caps() {
  local QWEN4INS_out QWEN4INS_bus QWEN4INS_cap
  command -v nvidia-smi >/dev/null 2>&1 || return 0
  QWEN4INS_out=$(nvidia-smi --query-gpu=pci.bus_id,compute_cap --format=csv,noheader 2>/dev/null) || return 0
  while IFS=', ' read -r QWEN4INS_bus QWEN4INS_cap; do
    [[ $QWEN4INS_cap =~ ^([0-9]+)\.([0-9])$ ]] || continue
    printf '%s\t%s\n' "$(normalize_pci "$QWEN4INS_bus")" "$((10#${BASH_REMATCH[1]} * 10 + BASH_REMATCH[2]))"
  done <<<"$QWEN4INS_out"
  return 0
}

# Print the vendors of display controllers (nvidia, amd, intel) found on PCI.
gpu_vendors() {
  local QWEN4INS_dev QWEN4INS_class QWEN4INS_vendor
  for QWEN4INS_dev in /sys/bus/pci/devices/*; do
    [[ -r $QWEN4INS_dev/class && -r $QWEN4INS_dev/vendor ]] || continue
    QWEN4INS_class=$(<"$QWEN4INS_dev/class"); QWEN4INS_vendor=$(<"$QWEN4INS_dev/vendor")
    [[ $QWEN4INS_class == 0x03* ]] || continue
    case $QWEN4INS_vendor in
      0x10de) echo nvidia ;;
      0x1002) echo amd ;;
      0x8086) echo intel ;;
    esac
  done | sort -u
}

# Suggest a backend from the detected GPUs.  CUDA is suggested only when the NVIDIA driver
# works (nvidia-smi), since the installer does not install drivers.  cuda13 needs driver
# 580 or later and does not run on GPUs with a compute capability below 7.5 ("no kernel
# image is available for execution on the device"), so it is suggested only when every
# NVIDIA GPU is known to have 7.5 or higher.
detect_gpu() {
  local QWEN4INS_vendors QWEN4INS_major QWEN4INS_caps QWEN4INS_min
  QWEN4INS_vendors=$(gpu_vendors)
  QWEN4INS_major=$(nvidia_driver_major)
  if grep -qx nvidia <<<"$QWEN4INS_vendors" && [[ -n $QWEN4INS_major ]]; then
    QWEN4INS_caps=$(nvidia_compute_caps)
    QWEN4INS_min=$(cut -f2 <<<"$QWEN4INS_caps" | sort -n | sed -n '1p')
    if ((QWEN4INS_major >= 580)) && [[ -n $QWEN4INS_min ]] && ((QWEN4INS_min >= QWEN4INS_CUDA13_MIN_CAP)); then
      echo cuda13
    else
      echo cuda12
    fi
  elif grep -qx amd <<<"$QWEN4INS_vendors"; then
    echo vulkan
  else
    echo cpu
  fi
}

# ------------------------------------------------------------- GPU selection
#
# GPUs are selected by PCI address (stable across reboots and backends) and passed to
# llama-server through the backend's own variable, mapped when the unit is written:
#   CUDA   CUDA_VISIBLE_DEVICES=<GPU UUIDs from nvidia-smi>
#   ROCm   ROCR_VISIBLE_DEVICES=<GPU agent indices, in KFD topology node order>
#   Vulkan GGML_VK_VISIBLE_DEVICES=<indices in vkEnumeratePhysicalDevices order>
# Before start-up, a test run of llama-server with -lv 4 (probe_gpus) shows the devices it
# uses ("using device ... (<PCI address>)"), which report_gpus compares with the selection.

# normalize_pci ADDRESS: print a PCI address as dddd:bb:dd.f (lower case), or nothing if invalid.
normalize_pci() {
  local QWEN4INS_a=${1,,}
  [[ $QWEN4INS_a =~ ^[0-9a-f]{2}:[0-9a-f]{2}\.[0-7]$ ]] && QWEN4INS_a="0000:$QWEN4INS_a"
  [[ $QWEN4INS_a =~ ^([0-9a-f]{4,8}):([0-9a-f]{2}:[0-9a-f]{2}\.[0-7])$ ]] || return 0
  printf '%04x:%s\n' "$((16#${BASH_REMATCH[1]}))" "${BASH_REMATCH[2]}"
}

# Print the PID of the installed llama-server, or nothing if it is not running.
own_pid() {
  local QWEN4INS_pid
  QWEN4INS_pid=$(systemctl show -p MainPID --value "$QWEN4INS_UNIT" 2>/dev/null || true)
  [[ $QWEN4INS_pid =~ ^[1-9][0-9]*$ ]] && echo "$QWEN4INS_pid"
  return 0
}

# Print "PCI address<TAB>MiB" for the GPU memory the installed llama-server uses now, so
# that a re-run does not count it as memory in use (NVIDIA only).
own_gpu_usage() {
  local QWEN4INS_pid QWEN4INS_out QWEN4INS_p QWEN4INS_mib QWEN4INS_bus
  command -v nvidia-smi >/dev/null 2>&1 || return 0
  QWEN4INS_pid=$(own_pid)
  [[ -n $QWEN4INS_pid ]] || return 0
  QWEN4INS_out=$(nvidia-smi --query-compute-apps=pid,used_memory,gpu_bus_id --format=csv,noheader,nounits 2>/dev/null) || return 0
  while IFS=', ' read -r QWEN4INS_p QWEN4INS_mib QWEN4INS_bus; do
    if [[ $QWEN4INS_p == "$QWEN4INS_pid" && $QWEN4INS_mib =~ ^[0-9]+$ ]]; then
      printf '%s\t%s\n' "$(normalize_pci "$QWEN4INS_bus")" "$QWEN4INS_mib"
    fi
  done <<<"$QWEN4INS_out"
  return 0
}

# Print "PCI address<TAB>maker<TAB>total bytes<TAB>used bytes<TAB>name" for the GPUs the
# selected backend can use (0 bytes: unknown).  "used" does not count the installed
# llama-server.
gpu_devices() {
  local QWEN4INS_vendors QWEN4INS_dev QWEN4INS_pci QWEN4INS_vendor QWEN4INS_maker QWEN4INS_name QWEN4INS_total QWEN4INS_used QWEN4INS_smi="" QWEN4INS_own="" QWEN4INS_bus QWEN4INS_t QWEN4INS_u
  case ${QWEN4INS_VAL[BACKEND]} in
    cuda12|cuda13) QWEN4INS_vendors="0x10de" ;;
    rocm) QWEN4INS_vendors="0x1002" ;;
    vulkan) QWEN4INS_vendors="0x10de 0x1002 0x8086" ;;
    *) return 0 ;;
  esac
  if command -v nvidia-smi >/dev/null 2>&1; then
    QWEN4INS_smi=$(nvidia-smi --query-gpu=pci.bus_id,memory.total,memory.used --format=csv,noheader,nounits 2>/dev/null || true)
    QWEN4INS_own=$(own_gpu_usage)
  fi
  for QWEN4INS_dev in /sys/bus/pci/devices/*; do
    [[ -r $QWEN4INS_dev/class && -r $QWEN4INS_dev/vendor ]] || continue
    [[ $(<"$QWEN4INS_dev/class") == 0x03* ]] || continue
    QWEN4INS_vendor=$(<"$QWEN4INS_dev/vendor")
    [[ " $QWEN4INS_vendors " == *" $QWEN4INS_vendor "* ]] || continue
    case $QWEN4INS_vendor in
      0x10de) QWEN4INS_maker=nvidia ;;
      0x1002) QWEN4INS_maker=amd ;;
      *) QWEN4INS_maker=intel ;;
    esac
    QWEN4INS_pci=$(basename "$QWEN4INS_dev")
    QWEN4INS_name=""
    command -v lspci >/dev/null 2>&1 && QWEN4INS_name=$(lspci -vmm -s "$QWEN4INS_pci" 2>/dev/null | sed -n 's/^Device:[[:space:]]*//p;T;q' || true)
    [[ -n $QWEN4INS_name ]] || QWEN4INS_name="${QWEN4INS_vendor#0x}:$(sed 's/^0x//' "$QWEN4INS_dev/device")"
    QWEN4INS_total=0; QWEN4INS_used=0
    if [[ -r $QWEN4INS_dev/mem_info_vram_total ]]; then
      QWEN4INS_total=$(cat "$QWEN4INS_dev/mem_info_vram_total" 2>/dev/null || echo 0)
      QWEN4INS_used=$(cat "$QWEN4INS_dev/mem_info_vram_used" 2>/dev/null || echo 0)
      [[ $QWEN4INS_total =~ ^[0-9]+$ ]] || QWEN4INS_total=0
      [[ $QWEN4INS_used =~ ^[0-9]+$ ]] || QWEN4INS_used=0
    else
      while IFS=', ' read -r QWEN4INS_bus QWEN4INS_t QWEN4INS_u; do
        [[ $(normalize_pci "$QWEN4INS_bus") == "$QWEN4INS_pci" && $QWEN4INS_t =~ ^[0-9]+$ ]] || continue
        QWEN4INS_total=$((QWEN4INS_t * 1024 * 1024))
        if [[ $QWEN4INS_u =~ ^[0-9]+$ ]]; then QWEN4INS_used=$((QWEN4INS_u * 1024 * 1024)); fi
      done <<<"$QWEN4INS_smi"
      while IFS=$'\t' read -r QWEN4INS_bus QWEN4INS_u; do
        if [[ $QWEN4INS_bus == "$QWEN4INS_pci" ]]; then QWEN4INS_used=$((QWEN4INS_used - QWEN4INS_u * 1024 * 1024)); fi
      done <<<"$QWEN4INS_own"
      ((QWEN4INS_used >= 0)) || QWEN4INS_used=0
    fi
    printf '%s\t%s\t%s\t%s\t%s\n' "$QWEN4INS_pci" "$QWEN4INS_maker" "$QWEN4INS_total" "$QWEN4INS_used" "$QWEN4INS_name"
  done
}

# gpu_ranked DEVICES: sort the gpu_devices lines by preference: NVIDIA, AMD, then Intel;
# then the most free memory, then the largest memory, then the PCI address.
gpu_ranked() {
  [[ -n $1 ]] || return 0
  awk -F '\t' -v OFS='\t' '{print ($2 == "nvidia" ? 0 : $2 == "amd" ? 1 : 2), $3 - $4, $0}' <<<"$1" \
    | LC_ALL=C sort -t $'\t' -k1,1n -k2,2nr -k5,5nr -k3,3 | cut -f3-
}

# gpu_free DEVICES [all]: print the free memory in bytes of the selected GPUs (of every
# GPU with "all") and their number, separated by a space.
gpu_free() {
  awk -F '\t' -v sel=",${2:-${QWEN4INS_VAL[GPUS]}}," '
    sel == ",all," || index(sel, "," $1 ",") {free += $3 - $4; n++}
    END {printf "%.0f %d\n", free, n}' <<<"$1"
}

# True if llama-server has to be limited to a part of the GPUs of the backend.
gpus_restricted() {
  local QWEN4INS_pci
  [[ ${QWEN4INS_VAL[BACKEND]} != cpu && -n ${QWEN4INS_VAL[GPUS]} && ${QWEN4INS_VAL[GPUS]} != all ]] || return 1
  while IFS=$'\t' read -r QWEN4INS_pci _; do
    [[ -z $QWEN4INS_pci || ",${QWEN4INS_VAL[GPUS]}," == *",$QWEN4INS_pci,"* ]] || return 0
  done <<<"$(gpu_devices)"
  return 1
}

# Print "UUID<TAB>PCI address" for each NVIDIA GPU.
cuda_devices() {
  local QWEN4INS_out QWEN4INS_uuid QWEN4INS_bus
  QWEN4INS_out=$(nvidia-smi --query-gpu=uuid,pci.bus_id --format=csv,noheader 2>/dev/null) || return 0
  while IFS=', ' read -r QWEN4INS_uuid QWEN4INS_bus; do
    [[ -n $QWEN4INS_uuid ]] && printf '%s\t%s\n' "$QWEN4INS_uuid" "$(normalize_pci "$QWEN4INS_bus")"
  done <<<"$QWEN4INS_out"
  return 0
}

# Print "index<TAB>PCI address" for each GPU agent in ROCR_VISIBLE_DEVICES order (KFD topology nodes).
rocm_devices() {
  local QWEN4INS_nodes=/sys/class/kfd/kfd/topology/nodes QWEN4INS_n=0 QWEN4INS_idx=0 QWEN4INS_props QWEN4INS_domain QWEN4INS_loc
  while [[ -d $QWEN4INS_nodes/$QWEN4INS_n ]]; do
    if [[ $(<"$QWEN4INS_nodes/$QWEN4INS_n/gpu_id") != 0 ]]; then
      QWEN4INS_props=$(<"$QWEN4INS_nodes/$QWEN4INS_n/properties")
      QWEN4INS_domain=$(awk '$1 == "domain" {print $2}' <<<"$QWEN4INS_props")
      QWEN4INS_loc=$(awk '$1 == "location_id" {print $2}' <<<"$QWEN4INS_props")
      printf '%d\t%04x:%02x:%02x.%x\n' "$QWEN4INS_idx" "${QWEN4INS_domain:-0}" $((QWEN4INS_loc >> 8)) $(((QWEN4INS_loc >> 3) & 31)) $((QWEN4INS_loc & 7))
      QWEN4INS_idx=$((QWEN4INS_idx + 1))
    fi
    QWEN4INS_n=$((QWEN4INS_n + 1))
  done
}

# Print "index<TAB>PCI address<TAB>type<TAB>name" for each Vulkan physical device ("-" if the
# PCI address is unknown), in vkEnumeratePhysicalDevices order.  Needs libvulkan1 and python3.
vulkan_devices() {
  python3 -I - <<'PY'
import ctypes
import sys

c_u32, c_vp = ctypes.c_uint32, ctypes.c_void_p
try:
    vk = ctypes.CDLL("libvulkan.so.1")
except OSError as e:
    sys.exit(f"cannot load libvulkan.so.1: {e}")


class AppInfo(ctypes.Structure):
    _fields_ = [("sType", c_u32), ("pNext", c_vp), ("pApplicationName", ctypes.c_char_p),
                ("applicationVersion", c_u32), ("pEngineName", ctypes.c_char_p),
                ("engineVersion", c_u32), ("apiVersion", c_u32)]


class InstanceInfo(ctypes.Structure):
    _fields_ = [("sType", c_u32), ("pNext", c_vp), ("flags", c_u32),
                ("pApplicationInfo", ctypes.POINTER(AppInfo)), ("enabledLayerCount", c_u32),
                ("ppEnabledLayerNames", c_vp), ("enabledExtensionCount", c_u32),
                ("ppEnabledExtensionNames", c_vp)]


class ExtensionProperties(ctypes.Structure):
    _fields_ = [("extensionName", ctypes.c_char * 256), ("specVersion", c_u32)]


class PciBusInfo(ctypes.Structure):  # VkPhysicalDevicePCIBusInfoPropertiesEXT
    _fields_ = [("sType", c_u32), ("pNext", c_vp), ("pciDomain", c_u32), ("pciBus", c_u32),
                ("pciDevice", c_u32), ("pciFunction", c_u32)]


class Properties2(ctypes.Structure):  # VkPhysicalDeviceProperties2; properties is 824 bytes
    _fields_ = [("sType", c_u32), ("pNext", c_vp), ("properties", ctypes.c_uint8 * 1024)]


vk.vkCreateInstance.argtypes = [ctypes.POINTER(InstanceInfo), c_vp, ctypes.POINTER(c_vp)]
vk.vkCreateInstance.restype = ctypes.c_int32
vk.vkDestroyInstance.argtypes = [c_vp, c_vp]
vk.vkDestroyInstance.restype = None
vk.vkEnumeratePhysicalDevices.argtypes = [c_vp, ctypes.POINTER(c_u32), c_vp]
vk.vkEnumeratePhysicalDevices.restype = ctypes.c_int32
vk.vkEnumerateDeviceExtensionProperties.argtypes = [c_vp, ctypes.c_char_p, ctypes.POINTER(c_u32), c_vp]
vk.vkEnumerateDeviceExtensionProperties.restype = ctypes.c_int32
vk.vkGetPhysicalDeviceProperties2.argtypes = [c_vp, ctypes.POINTER(Properties2)]
vk.vkGetPhysicalDeviceProperties2.restype = None

app = AppInfo(0, None, b"qwen4-installer", 0, None, 0, (1 << 22) | (1 << 12))  # Vulkan 1.1
info = InstanceInfo(1, None, 0, ctypes.pointer(app), 0, None, 0, None)
instance = c_vp()
if vk.vkCreateInstance(ctypes.byref(info), None, ctypes.byref(instance)) != 0:
    sys.exit("vkCreateInstance failed")
try:
    count = c_u32()
    vk.vkEnumeratePhysicalDevices(instance, ctypes.byref(count), None)
    devices = (c_vp * count.value)()
    vk.vkEnumeratePhysicalDevices(instance, ctypes.byref(count), devices)
    types = {0: "other", 1: "integrated", 2: "discrete", 3: "virtual", 4: "cpu"}
    for i in range(count.value):
        dev = c_vp(devices[i])
        n = c_u32()
        vk.vkEnumerateDeviceExtensionProperties(dev, None, ctypes.byref(n), None)
        exts = (ExtensionProperties * n.value)()
        vk.vkEnumerateDeviceExtensionProperties(dev, None, ctypes.byref(n), exts)
        has_pci = any(e.extensionName == b"VK_EXT_pci_bus_info" for e in exts)
        pci = PciBusInfo(1000212000, None)
        props = Properties2(1000059001, ctypes.cast(ctypes.pointer(pci), c_vp) if has_pci else None)
        vk.vkGetPhysicalDeviceProperties2(dev, ctypes.byref(props))
        raw = bytes(props.properties)
        dev_type = int.from_bytes(raw[16:20], "little")
        name = raw[20:276].split(b"\0", 1)[0].decode("utf-8", "replace")
        address = (f"{pci.pciDomain:04x}:{pci.pciBus:02x}:{pci.pciDevice:02x}.{pci.pciFunction:x}"
                   if has_pci else "-")
        print(f"{i}\t{address}\t{types.get(dev_type, 'other')}\t{name}")
finally:
    vk.vkDestroyInstance(instance, None)
PY
}

# Print the Environment= lines that restrict llama-server to the selected GPUs (none when
# every GPU of the backend is selected).
gpu_environment() {
  local QWEN4INS_b=${QWEN4INS_VAL[BACKEND]} QWEN4INS_map QWEN4INS_p QWEN4INS_id QWEN4INS_var QWEN4INS_ids=()
  case $QWEN4INS_b in cuda12|cuda13) echo "Environment=CUDA_DEVICE_ORDER=PCI_BUS_ID" ;; esac
  gpus_restricted || return 0
  case $QWEN4INS_b in
    cuda12|cuda13) QWEN4INS_var=CUDA_VISIBLE_DEVICES; QWEN4INS_map=$(cuda_devices) ;;
    rocm) QWEN4INS_var=ROCR_VISIBLE_DEVICES; QWEN4INS_map=$(rocm_devices) ;;
    vulkan) QWEN4INS_var=GGML_VK_VISIBLE_DEVICES
            QWEN4INS_map=$(vulkan_devices) || die "cannot list the Vulkan devices; re-run with --gpus all" ;;
  esac
  for QWEN4INS_p in ${QWEN4INS_VAL[GPUS]//,/ }; do
    QWEN4INS_id=$(awk -F '\t' -v p="$QWEN4INS_p" '$2 == p {print $1; exit}' <<<"$QWEN4INS_map")
    [[ -n $QWEN4INS_id ]] || die "GPU $QWEN4INS_p was not found by the $QWEN4INS_b backend; re-run with --gpus all"
    QWEN4INS_ids+=("$QWEN4INS_id")
  done
  echo "Environment=$QWEN4INS_var=$(IFS=,; echo "${QWEN4INS_ids[*]}")"
}

gpu_label() {
  local QWEN4INS_list QWEN4INS_pci QWEN4INS_total QWEN4INS_name QWEN4INS_text=""
  [[ ${QWEN4INS_VAL[BACKEND]} != cpu ]] || { echo "none (cpu backend)"; return 0; }
  QWEN4INS_list=$(gpu_devices)
  if [[ ${QWEN4INS_VAL[GPUS]} == all ]]; then
    echo "all ($(grep -c . <<<"$QWEN4INS_list" || true) detected)"
    return 0
  fi
  while IFS=$'\t' read -r QWEN4INS_pci _ QWEN4INS_total _ QWEN4INS_name; do
    [[ -n $QWEN4INS_pci && ",${QWEN4INS_VAL[GPUS]}," == *",$QWEN4INS_pci,"* ]] || continue
    QWEN4INS_text+="${QWEN4INS_text:+, }$QWEN4INS_pci $QWEN4INS_name"
    ((QWEN4INS_total == 0)) || QWEN4INS_text+=" ($(human "$QWEN4INS_total"))"
  done <<<"$QWEN4INS_list"
  echo "${QWEN4INS_text:-${QWEN4INS_VAL[GPUS]//,/, }}"
}

validate_backend() {
  QWEN4INS_VAL[BACKEND]=${QWEN4INS_VAL[BACKEND],,}
  [[ " $QWEN4INS_BACKENDS " == *" ${QWEN4INS_VAL[BACKEND]} "* ]] || die "backend must be one of: $QWEN4INS_BACKENDS"
}

# Check the GPU selection.  An empty selection (the default) becomes one GPU, the first of
# gpu_ranked, or "all" when the installer cannot list the GPUs of the backend.
validate_gpus() {
  local QWEN4INS_v=${QWEN4INS_VAL[GPUS],,} QWEN4INS_devs QWEN4INS_list QWEN4INS_p QWEN4INS_a QWEN4INS_out=()
  if [[ ${QWEN4INS_VAL[BACKEND]} == cpu ]]; then
    [[ -z ${QWEN4INS_FROM_USER[GPUS]:-} ]] || warn "--gpus is ignored with the cpu backend"
    QWEN4INS_VAL[GPUS]=""; return 0
  fi
  if [[ $QWEN4INS_v == all ]]; then QWEN4INS_VAL[GPUS]=all; return 0; fi
  QWEN4INS_devs=$(gpu_devices)
  QWEN4INS_list=$(cut -f1 <<<"$QWEN4INS_devs")
  for QWEN4INS_p in ${QWEN4INS_v//,/ }; do
    QWEN4INS_a=$(normalize_pci "$QWEN4INS_p")
    [[ -n $QWEN4INS_a ]] || die "invalid PCI address in --gpus: $QWEN4INS_p (use e.g. 0000:03:00.0, or all)"
    if ! grep -qx "$QWEN4INS_a" <<<"$QWEN4INS_list"; then
      if [[ -n ${QWEN4INS_FROM_USER[GPUS]:-} ]]; then
        die "GPU $QWEN4INS_a is not available for the ${QWEN4INS_VAL[BACKEND]} backend (available: $(paste -sd' ' <<<"$QWEN4INS_list"))"
      fi
      warn "the saved GPU selection ($QWEN4INS_v) does not match this machine; choosing a GPU again"
      QWEN4INS_out=(); break
    fi
    [[ " ${QWEN4INS_out[*]} " == *" $QWEN4INS_a "* ]] || QWEN4INS_out+=("$QWEN4INS_a")
  done
  if ((${#QWEN4INS_out[@]} > 0)); then
    QWEN4INS_VAL[GPUS]=$(IFS=,; echo "${QWEN4INS_out[*]}")
  else
    QWEN4INS_VAL[GPUS]=$(gpu_ranked "$QWEN4INS_devs" | sed -n '1p' | cut -f1)
    [[ -n ${QWEN4INS_VAL[GPUS]} ]] || QWEN4INS_VAL[GPUS]=all
  fi
}

# Ask which GPUs to use when the backend sees two or more.
prompt_gpus() {
  local QWEN4INS_list QWEN4INS_pcis=() QWEN4INS_pci QWEN4INS_maker QWEN4INS_total QWEN4INS_used QWEN4INS_name QWEN4INS_mem QWEN4INS_i QWEN4INS_default="" QWEN4INS_answer QWEN4INS_tok QWEN4INS_sel=() QWEN4INS_ok
  [[ ${QWEN4INS_VAL[BACKEND]} != cpu && -z ${QWEN4INS_FROM_USER[GPUS]:-} && $QWEN4INS_INTERACTIVE == yes ]] || return 0
  QWEN4INS_list=$(gpu_devices)
  [[ -n $QWEN4INS_list ]] || return 0
  while IFS=$'\t' read -r QWEN4INS_pci _; do QWEN4INS_pcis+=("$QWEN4INS_pci"); done <<<"$QWEN4INS_list"
  ((${#QWEN4INS_pcis[@]} >= 2)) || return 0
  echo "GPUs available to the ${QWEN4INS_VAL[BACKEND]} backend:"
  QWEN4INS_i=0
  while IFS=$'\t' read -r QWEN4INS_pci QWEN4INS_maker QWEN4INS_total QWEN4INS_used QWEN4INS_name; do
    QWEN4INS_i=$((QWEN4INS_i + 1))
    QWEN4INS_mem=""
    ((QWEN4INS_total == 0)) || QWEN4INS_mem=" ($(human "$QWEN4INS_total"), $(human "$QWEN4INS_used") in use)"
    printf '  %d) %s  %-6s %s%s\n' "$QWEN4INS_i" "$QWEN4INS_pci" "$QWEN4INS_maker" "$QWEN4INS_name" "$QWEN4INS_mem"
  done <<<"$QWEN4INS_list"
  if [[ ${QWEN4INS_VAL[GPUS]} == all ]]; then
    QWEN4INS_default=all
  else
    for QWEN4INS_i in "${!QWEN4INS_pcis[@]}"; do
      [[ ",${QWEN4INS_VAL[GPUS]}," == *",${QWEN4INS_pcis[$QWEN4INS_i]},"* ]] && QWEN4INS_default+="${QWEN4INS_default:+,}$((QWEN4INS_i + 1))"
    done
  fi
  while :; do
    read -r -p "GPUs to use (numbers such as 1 or 1,2; or all) [$QWEN4INS_default]: " QWEN4INS_answer || die "no input"
    QWEN4INS_answer=${QWEN4INS_answer:-$QWEN4INS_default}
    if [[ ${QWEN4INS_answer,,} == all ]]; then QWEN4INS_VAL[GPUS]=all; return 0; fi
    QWEN4INS_sel=(); QWEN4INS_ok=yes
    for QWEN4INS_tok in ${QWEN4INS_answer//,/ }; do
      if [[ $QWEN4INS_tok =~ ^[0-9]+$ ]] && ((QWEN4INS_tok >= 1 && QWEN4INS_tok <= ${#QWEN4INS_pcis[@]})); then
        QWEN4INS_pci=${QWEN4INS_pcis[$((QWEN4INS_tok - 1))]}
        [[ " ${QWEN4INS_sel[*]} " == *" $QWEN4INS_pci "* ]] || QWEN4INS_sel+=("$QWEN4INS_pci")
      else
        QWEN4INS_ok=no
      fi
    done
    if [[ $QWEN4INS_ok == yes && ${#QWEN4INS_sel[@]} -gt 0 ]]; then
      QWEN4INS_VAL[GPUS]=$(IFS=,; echo "${QWEN4INS_sel[*]}")
      return 0
    fi
    warn "answer numbers between 1 and ${#QWEN4INS_pcis[@]} separated by commas, or all"
  done
}

# ------------------------------------------------------- network interfaces
#
# nginx cannot bind to an interface, so the selected interfaces are turned into their
# current addresses when the configuration is written (re-run the installer if an address
# changes).  127.0.0.1 (and ::1) are always included so that local clients and the test at
# the end keep working.  ufw rules are limited with "in on IF".

# Print "interface<TAB>address address ..." for each interface with a global address
# (container and VM bridges excluded; temporary/deprecated IPv6 addresses skipped).
net_interfaces() {
  local QWEN4INS_out QWEN4INS_ifc QWEN4INS_fam QWEN4INS_addr QWEN4INS_rest QWEN4INS_order=()
  local -A QWEN4INS_addrs=()
  QWEN4INS_out=$(ip -o addr show scope global 2>/dev/null || true)
  while read -r _ QWEN4INS_ifc QWEN4INS_fam QWEN4INS_addr QWEN4INS_rest; do
    [[ -n $QWEN4INS_ifc && ( $QWEN4INS_fam == inet || $QWEN4INS_fam == inet6 ) ]] || continue
    [[ $QWEN4INS_rest == *temporary* || $QWEN4INS_rest == *deprecated* || $QWEN4INS_rest == *tentative* ]] && continue
    QWEN4INS_ifc=${QWEN4INS_ifc%%@*}
    case $QWEN4INS_ifc in lo|docker*|br-*|veth*|virbr*|lxdbr*|cni*) continue ;; esac
    [[ -n ${QWEN4INS_addrs[$QWEN4INS_ifc]+x} ]] || QWEN4INS_order+=("$QWEN4INS_ifc")
    QWEN4INS_addrs[$QWEN4INS_ifc]+="${QWEN4INS_addrs[$QWEN4INS_ifc]:+ }${QWEN4INS_addr%/*}"
  done <<<"$QWEN4INS_out"
  for QWEN4INS_ifc in "${QWEN4INS_order[@]}"; do
    printf '%s\t%s\n' "$QWEN4INS_ifc" "${QWEN4INS_addrs[$QWEN4INS_ifc]}"
  done
}

# Print the addresses of the selected interfaces, one per line (nothing for "all").
listen_addresses() {
  local QWEN4INS_list QWEN4INS_ifc QWEN4INS_addr_list=()
  [[ ${QWEN4INS_VAL[INTERFACES]} != all ]] || return 0
  QWEN4INS_list=$(net_interfaces)
  for QWEN4INS_ifc in ${QWEN4INS_VAL[INTERFACES]//,/ }; do
    read -r -a QWEN4INS_addr_list <<<"$(awk -F '\t' -v i="$QWEN4INS_ifc" '$1 == i {print $2}' <<<"$QWEN4INS_list")"
    ((${#QWEN4INS_addr_list[@]} == 0)) || printf '%s\n' "${QWEN4INS_addr_list[@]}"
  done
}

interfaces_label() {
  local QWEN4INS_list QWEN4INS_ifc QWEN4INS_out=""
  if [[ ${QWEN4INS_VAL[INTERFACES]} == all ]]; then echo "all"; return 0; fi
  QWEN4INS_list=$(net_interfaces)
  for QWEN4INS_ifc in ${QWEN4INS_VAL[INTERFACES]//,/ }; do
    QWEN4INS_out+="${QWEN4INS_out:+, }$QWEN4INS_ifc ($(awk -F '\t' -v i="$QWEN4INS_ifc" '$1 == i {gsub(/ /, ", ", $2); print $2}' <<<"$QWEN4INS_list"))"
  done
  echo "$QWEN4INS_out (and 127.0.0.1)"
}

validate_interfaces() {
  local QWEN4INS_v=${QWEN4INS_VAL[INTERFACES]} QWEN4INS_list QWEN4INS_ifc QWEN4INS_out=()
  if [[ -z $QWEN4INS_v || ${QWEN4INS_v,,} == all ]]; then QWEN4INS_VAL[INTERFACES]=all; return 0; fi
  QWEN4INS_list=$(net_interfaces | cut -f1)
  for QWEN4INS_ifc in ${QWEN4INS_v//,/ }; do
    [[ $QWEN4INS_ifc =~ ^[A-Za-z0-9_.:-]{1,15}$ ]] || die "invalid interface name: $QWEN4INS_ifc"
    if ! grep -qxF "$QWEN4INS_ifc" <<<"$QWEN4INS_list"; then
      if [[ -n ${QWEN4INS_FROM_USER[INTERFACES]:-} ]]; then
        die "interface $QWEN4INS_ifc has no global address (available: $(paste -sd' ' <<<"$QWEN4INS_list"))"
      fi
      warn "the saved interface selection ($QWEN4INS_v) does not match this machine; listening on all interfaces"
      QWEN4INS_VAL[INTERFACES]=all; return 0
    fi
    [[ " ${QWEN4INS_out[*]} " == *" $QWEN4INS_ifc "* ]] || QWEN4INS_out+=("$QWEN4INS_ifc")
  done
  QWEN4INS_VAL[INTERFACES]=$(IFS=,; echo "${QWEN4INS_out[*]}")
}

# Ask on which interfaces to accept connections when two or more have addresses.
prompt_interfaces() {
  local QWEN4INS_list QWEN4INS_names=() QWEN4INS_ifc QWEN4INS_addrs QWEN4INS_i QWEN4INS_default="" QWEN4INS_answer QWEN4INS_tok QWEN4INS_sel=() QWEN4INS_ok
  [[ -z ${QWEN4INS_FROM_USER[INTERFACES]:-} && $QWEN4INS_INTERACTIVE == yes ]] || return 0
  QWEN4INS_list=$(net_interfaces)
  [[ -n $QWEN4INS_list ]] || return 0
  while IFS=$'\t' read -r QWEN4INS_ifc QWEN4INS_addrs; do QWEN4INS_names+=("$QWEN4INS_ifc"); done <<<"$QWEN4INS_list"
  ((${#QWEN4INS_names[@]} >= 2)) || return 0
  echo "Network interfaces on which the web server accepts connections from other hosts"
  echo "(127.0.0.1 is always available on this machine):"
  QWEN4INS_i=0
  while IFS=$'\t' read -r QWEN4INS_ifc QWEN4INS_addrs; do
    QWEN4INS_i=$((QWEN4INS_i + 1))
    printf '  %d) %-12s %s\n' "$QWEN4INS_i" "$QWEN4INS_ifc" "${QWEN4INS_addrs// /, }"
  done <<<"$QWEN4INS_list"
  if [[ ${QWEN4INS_VAL[INTERFACES]} == all ]]; then
    QWEN4INS_default=all
  else
    for QWEN4INS_i in "${!QWEN4INS_names[@]}"; do
      [[ ",${QWEN4INS_VAL[INTERFACES]}," == *",${QWEN4INS_names[$QWEN4INS_i]},"* ]] && QWEN4INS_default+="${QWEN4INS_default:+,}$((QWEN4INS_i + 1))"
    done
  fi
  while :; do
    read -r -p "Interfaces (all, or numbers such as 1,2) [$QWEN4INS_default]: " QWEN4INS_answer || die "no input"
    QWEN4INS_answer=$(trim "$QWEN4INS_answer")
    QWEN4INS_answer=${QWEN4INS_answer:-$QWEN4INS_default}
    if [[ ${QWEN4INS_answer,,} == all ]]; then QWEN4INS_VAL[INTERFACES]=all; return 0; fi
    QWEN4INS_sel=(); QWEN4INS_ok=yes
    for QWEN4INS_tok in ${QWEN4INS_answer//,/ }; do
      if [[ $QWEN4INS_tok =~ ^[0-9]+$ ]] && ((QWEN4INS_tok >= 1 && QWEN4INS_tok <= ${#QWEN4INS_names[@]})); then
        QWEN4INS_ifc=${QWEN4INS_names[$((QWEN4INS_tok - 1))]}
        [[ " ${QWEN4INS_sel[*]} " == *" $QWEN4INS_ifc "* ]] || QWEN4INS_sel+=("$QWEN4INS_ifc")
      else
        QWEN4INS_ok=no
      fi
    done
    if [[ $QWEN4INS_ok == yes && ${#QWEN4INS_sel[@]} -gt 0 ]]; then
      QWEN4INS_VAL[INTERFACES]=$(IFS=,; echo "${QWEN4INS_sel[*]}")
      return 0
    fi
    warn "answer all, or numbers between 1 and ${#QWEN4INS_names[@]} separated by commas"
  done
}

# ------------------------------------------------------------------ prompts

# port_number TEXT: print TEXT as a TCP port number (1-65535), or nothing if it is not one.
port_number() {
  [[ $1 =~ ^[0-9]{1,5}$ ]] || return 0
  ((10#$1 >= 1 && 10#$1 <= 65535)) || return 0
  echo $((10#$1))
}

# port_problem TEXT: print why TEXT cannot be the web server port; nothing if it can.
# (web_port_in_use is with the other port checks under "preflight".)
port_problem() {
  local QWEN4INS_p
  QWEN4INS_p=$(port_number "$1")
  if [[ -z $QWEN4INS_p ]]; then
    echo "invalid port number: $1"
  elif web_port_in_use "$QWEN4INS_p"; then
    echo "TCP port $QWEN4INS_p is already in use by $(port_holder "$QWEN4INS_p")"
  fi
}

# prompt_port "prompt": ask for the web server port.  A port that cannot be used (held by
# another program, not a port number) is not accepted: the installer says why and asks for
# another one.
prompt_port() {
  local QWEN4INS_port=${QWEN4INS_VAL[WEB_PORT]} QWEN4INS_why QWEN4INS_answer QWEN4INS_asked=no
  [[ -z ${QWEN4INS_FROM_USER[WEB_PORT]:-} && $QWEN4INS_INTERACTIVE == yes ]] || return 0
  while :; do
    QWEN4INS_why=$(port_problem "$QWEN4INS_port")
    if [[ -z $QWEN4INS_why ]]; then
      [[ $QWEN4INS_asked == no ]] || break
      read -r -p "$1 [$QWEN4INS_port]: " QWEN4INS_answer || die "no input"
    else
      warn "$QWEN4INS_why"
      read -r -p "$1 (specify another port): " QWEN4INS_answer || die "no input"
    fi
    QWEN4INS_asked=yes
    QWEN4INS_answer=$(trim "$QWEN4INS_answer")
    [[ -z $QWEN4INS_answer ]] || QWEN4INS_port=$QWEN4INS_answer
  done
  QWEN4INS_VAL[WEB_PORT]=$(port_number "$QWEN4INS_port")
}

# Ask for the values that were not given, in the order of the README.  The GPU question
# depends on the backend, so the backend and the GPU selection are checked here, between
# the questions; validate checks everything else.  Nothing is asked when standard input is
# not a terminal (ask, ask_bool, prompt_gpus and prompt_port return at once).
prompt_values() {
  local QWEN4INS_vendors QWEN4INS_b QWEN4INS_q QWEN4INS_list=""
  ask DESTDIR "Install directory (becomes the home directory of the service user)"
  ask USER "Service user"
  for QWEN4INS_q in $QWEN4INS_QUANTS; do
    QWEN4INS_list+=$(printf '  %-11s download %8s; weights %7s in RAM and GPU memory, engram table %7s on the disk' "$QWEN4INS_q" \
      "$(gb "$(quant_size "$QWEN4INS_q" download)")" "$(gb "$(quant_size "$QWEN4INS_q" weights)")" "$(gb "$(quant_size "$QWEN4INS_q" table)")")$'\n'
  done
  ask QUANT "Quantization" "Quantizations of $QWEN4INS_MODEL_NAME (larger is closer to the original and slower):"$'\n'"${QWEN4INS_list%$'\n'}"
  QWEN4INS_vendors=$(gpu_vendors | paste -sd, -)
  if [[ $QWEN4INS_INTERACTIVE == yes && $QWEN4INS_vendors == *nvidia* && -z $(nvidia_driver_major) ]]; then
    warn "an NVIDIA GPU was found but nvidia-smi does not work; install the NVIDIA driver to use CUDA"
  fi
  QWEN4INS_list=""
  for QWEN4INS_b in $QWEN4INS_BACKENDS; do QWEN4INS_list+=$(printf '  %-7s %s' "$QWEN4INS_b" "${QWEN4INS_BACKEND_DESC[$QWEN4INS_b]}")$'\n'; done
  ask BACKEND "llama.cpp backend" "Detected GPUs: ${QWEN4INS_vendors:-none}.  Available llama.cpp backends:"$'\n'"${QWEN4INS_list%$'\n'}"
  validate_backend
  validate_gpus
  prompt_gpus
  ask CTX_SIZE "Context size (auto = the model maximum $QWEN4INS_NATIVE_CTX, reduced down to $QWEN4INS_FIT_CTX to fit the memory; or $QWEN4INS_MIN_CTX-$QWEN4INS_NATIVE_CTX)"
  prompt_port "Web server port"
  ask_bool WEB_API_KEY "Require the API key for the web chat page (coding agents always need it)?"
}

# Check the values (the backend and the GPUs are checked in prompt_values).
validate() {
  local QWEN4INS_d=${QWEN4INS_VAL[DESTDIR]} QWEN4INS_q QWEN4INS_found=""
  [[ $QWEN4INS_d == /* ]] || die "destdir must be an absolute path: $QWEN4INS_d"
  [[ $QWEN4INS_d =~ ^/[A-Za-z0-9._/-]+$ && $QWEN4INS_d != *//* && $QWEN4INS_d != */./* && $QWEN4INS_d != */../* && $QWEN4INS_d != */. && $QWEN4INS_d != */.. ]] \
    || die "destdir may contain only letters, digits and . _ - / : $QWEN4INS_d"
  QWEN4INS_d=${QWEN4INS_d%/}; QWEN4INS_VAL[DESTDIR]=$QWEN4INS_d
  case $QWEN4INS_d in
    ""|/bin|/boot|/dev|/etc|/home|/lib|/lib64|/media|/mnt|/opt|/proc|/root|/run|/sbin|/srv|/sys|/tmp|/usr|/usr/*|/var|/var/lib|/etc/*|/proc/*|/sys/*|/dev/*|/run/*|/boot/*|/root/*)
      die "destdir must not be a system directory: $QWEN4INS_d" ;;
  esac
  [[ ${QWEN4INS_VAL[USER]} =~ ^[a-z_][a-z0-9_-]{0,31}$ ]] || die "invalid user name: ${QWEN4INS_VAL[USER]}"
  [[ ${QWEN4INS_VAL[USER]} != root ]] || die "the service user must not be root"
  QWEN4INS_VAL[MODEL]=${QWEN4INS_VAL[MODEL],,}
  [[ " $QWEN4INS_MODELS " == *" ${QWEN4INS_VAL[MODEL]} "* ]] || die "model must be one of: $QWEN4INS_MODELS"
  for QWEN4INS_q in $QWEN4INS_QUANTS; do
    [[ ${QWEN4INS_q,,} != "${QWEN4INS_VAL[QUANT],,}" ]] || QWEN4INS_found=$QWEN4INS_q
  done
  [[ -n $QWEN4INS_found ]] || die "quantization must be one of: $QWEN4INS_QUANTS"
  QWEN4INS_VAL[QUANT]=$QWEN4INS_found
  QWEN4INS_VAL[CTX_SIZE]=${QWEN4INS_VAL[CTX_SIZE],,}
  if [[ ${QWEN4INS_VAL[CTX_SIZE]} != auto ]]; then
    [[ ${QWEN4INS_VAL[CTX_SIZE]} =~ ^[0-9]{1,7}$ ]] || die "context size must be auto or an integer: ${QWEN4INS_VAL[CTX_SIZE]}"
    QWEN4INS_VAL[CTX_SIZE]=$((10#${QWEN4INS_VAL[CTX_SIZE]}))
    ((QWEN4INS_VAL[CTX_SIZE] >= QWEN4INS_MIN_CTX && QWEN4INS_VAL[CTX_SIZE] <= QWEN4INS_NATIVE_CTX)) \
      || die "context size must be auto or between $QWEN4INS_MIN_CTX and $QWEN4INS_NATIVE_CTX"
  fi
  [[ -n $(port_number "${QWEN4INS_VAL[WEB_PORT]}") ]] || die "invalid port number: ${QWEN4INS_VAL[WEB_PORT]}"
  QWEN4INS_VAL[WEB_PORT]=$(port_number "${QWEN4INS_VAL[WEB_PORT]}")
  QWEN4INS_VAL[KV]=${QWEN4INS_VAL[KV],,}
  [[ " $QWEN4INS_KV_TYPES " == *" ${QWEN4INS_VAL[KV]} "* ]] || die "KV format must be one of: $QWEN4INS_KV_TYPES"
  validate_interfaces
}

key_label() { if [[ $1 == yes ]]; then echo "required"; else echo "not required"; fi; }

show_summary() {
  local QWEN4INS_q=${QWEN4INS_VAL[QUANT]} QWEN4INS_others
  cat <<EOF

Installation settings:
  Install directory    : ${QWEN4INS_VAL[DESTDIR]}
  Service user         : ${QWEN4INS_VAL[USER]}
  Model                : $QWEN4INS_MODEL_NAME $QWEN4INS_q (download $(gb "$(quant_size "$QWEN4INS_q" download)"): weights $(gb "$(quant_size "$QWEN4INS_q" weights)"), engram table $(gb "$(quant_size "$QWEN4INS_q" table)"))
  llama.cpp            : $QWEN4INS_LLAMA_TAG, backend ${QWEN4INS_VAL[BACKEND]} (${QWEN4INS_BACKEND_DESC[${QWEN4INS_VAL[BACKEND]}]})
  GPUs                 : $(gpu_label)
  Context size         : $(ctx_label)
  KV format            : ${QWEN4INS_VAL[KV]}
  MTP                  : ${QWEN4INS_VAL[MTP]}
  Vision               : ${QWEN4INS_VAL[VISION]}
  Web server           : port ${QWEN4INS_VAL[WEB_PORT]} (nginx)
  Listen on            : $(interfaces_label)
  Open port in ufw     : $(ufw_label)
  llama-server         : UNIX socket $QWEN4INS_SOCKET (reached through the web server only)
  API key, web page    : $(key_label "${QWEN4INS_VAL[WEB_API_KEY]}")
  API key, agents      : required (always)
EOF
  QWEN4INS_others=$(exclusive_units_in_use | paste -sd, -)
  if [[ -n $QWEN4INS_others ]]; then
    echo "  Other services       : ${QWEN4INS_others//,/, } will be stopped and disabled"
  fi
  echo
  if [[ $QWEN4INS_INTERACTIVE == yes && $QWEN4INS_ASSUME_YES != yes ]]; then
    confirm "Proceed with the installation?" || die "aborted"
  fi
}

# -------------------------------------------------------------- preflight

check_platform() {
  [[ $EUID -eq 0 ]] || die "run as root (e.g. sudo bash $0)"
  [[ $(uname -m) == x86_64 ]] || die "only x86_64 is supported (found $(uname -m))"
  [[ -r /etc/os-release ]] || die "cannot read /etc/os-release"
  local QWEN4INS_id QWEN4INS_version
  # Parse instead of sourcing, so that os-release cannot clash with our variables.
  QWEN4INS_id=$(sed -n 's/^ID=//p' /etc/os-release | tr -d '"')
  QWEN4INS_version=$(sed -n 's/^VERSION_ID=//p' /etc/os-release | tr -d '"')
  [[ $QWEN4INS_id == ubuntu && $QWEN4INS_version == 26.04 ]] || die "only Ubuntu 26.04 is supported (found ${QWEN4INS_id:-?} ${QWEN4INS_version:-?})"
  if [[ -e /proc/sys/fs/binfmt_misc/WSLInterop || -n ${WSL_DISTRO_NAME:-} ]] || grep -qi microsoft /proc/version 2>/dev/null; then
    die "Ubuntu on WSL is not supported"
  fi
  command -v systemctl >/dev/null || die "systemd is required"
}

# port_in_use_by_others PORT [UNIT]: is TCP port PORT used by a process that does not
# belong to the systemd unit UNIT?
port_in_use_by_others() {
  local QWEN4INS_port=$1 QWEN4INS_unit=${2:-} QWEN4INS_listeners QWEN4INS_pids QWEN4INS_pid
  QWEN4INS_listeners=$(ss -Hltnp "sport = :$QWEN4INS_port" 2>/dev/null) || QWEN4INS_listeners=""
  [[ -n $QWEN4INS_listeners ]] || return 1
  [[ -n $QWEN4INS_unit ]] || return 0
  QWEN4INS_pids=$(grep -o 'pid=[0-9]*' <<<"$QWEN4INS_listeners" | cut -d= -f2 | sort -u || true)
  [[ -n $QWEN4INS_pids ]] || return 0
  for QWEN4INS_pid in $QWEN4INS_pids; do
    grep -qsF "/$QWEN4INS_unit" "/proc/$QWEN4INS_pid/cgroup" || return 0
  done
  return 1
}

# port_holder PORT: print the programs listening on TCP port PORT, e.g. "nginx (pid 812)"
# (one process per program name).
port_holder() {
  local QWEN4INS_who
  QWEN4INS_who=$(ss -Hltnp "sport = :$1" 2>/dev/null | grep -o '("[^"]*",pid=[0-9]*' | sed 's/^("//; s/",pid=/\t/' \
    | awk -F '\t' '!seen[$1]++ {printf "%s%s (pid %s)", (n++ ? ", " : ""), $1, $2}' || true)
  echo "${QWEN4INS_who:-another program}"
}

# web_port_in_use PORT: is PORT held by another program?  nginx may hold it only when it
# was the web server port of this installation before (nginx is shared: on any other port
# it listens for another site).
web_port_in_use() {
  local QWEN4INS_unit=""
  [[ -f $QWEN4INS_NGINX_LINK && ${QWEN4INS_SAVED[WEB_PORT]:-} == "$1" ]] && QWEN4INS_unit=nginx.service
  port_in_use_by_others "$1" "$QWEN4INS_unit"
}

existing_dir() {  # nearest existing ancestor of $1
  local QWEN4INS_d=$1
  while [[ ! -d $QWEN4INS_d ]]; do QWEN4INS_d=$(dirname "$QWEN4INS_d"); done
  echo "$QWEN4INS_d"
}

# Print the bytes still to download for the selected quantization (and the vision
# projector): files that exist, and an engram table that another quantization can lend,
# are not counted; a partial download counts for what is missing.
missing_download() {
  local QWEN4INS_dir="${QWEN4INS_VAL[DESTDIR]}/models" QWEN4INS_need=0 QWEN4INS_path QWEN4INS_size QWEN4INS_kind QWEN4INS_list
  QWEN4INS_list=$(model_files)
  [[ ${QWEN4INS_VAL[VISION]} != yes ]] || QWEN4INS_list+=$'\n'"$QWEN4INS_MMPROJ vision"
  while read -r QWEN4INS_path _ QWEN4INS_size QWEN4INS_kind; do
    [[ ! -f $QWEN4INS_dir/$QWEN4INS_path ]] || continue
    [[ $QWEN4INS_kind != table || -z $(table_donor "$QWEN4INS_path" "$QWEN4INS_size") ]] || continue
    if [[ -f $QWEN4INS_dir/$QWEN4INS_path.part ]]; then
      QWEN4INS_size=$((QWEN4INS_size - $(stat -c %s "$QWEN4INS_dir/$QWEN4INS_path.part")))
      ((QWEN4INS_size >= 0)) || QWEN4INS_size=0
    fi
    QWEN4INS_need=$((QWEN4INS_need + QWEN4INS_size))
  done <<<"$QWEN4INS_list"
  echo "$QWEN4INS_need"
}

preflight() {
  local QWEN4INS_d=${QWEN4INS_VAL[DESTDIR]} QWEN4INS_u=${QWEN4INS_VAL[USER]} QWEN4INS_q=${QWEN4INS_VAL[QUANT]} QWEN4INS_b=${QWEN4INS_VAL[BACKEND]}
  local QWEN4INS_home QWEN4INS_need QWEN4INS_avail QWEN4INS_mem QWEN4INS_pid QWEN4INS_anon QWEN4INS_major QWEN4INS_devs="" QWEN4INS_vram=0 QWEN4INS_nsel=0 QWEN4INS_vram_all=0 QWEN4INS_nall=0 QWEN4INS_pci QWEN4INS_cap QWEN4INS_others QWEN4INS_text
  info "Checking prerequisites"
  # The web port may be held by nginx only if it was ours before.  (Interactively it was
  # already checked when it was asked; this is for a port given by option or taken without
  # asking.)
  if web_port_in_use "${QWEN4INS_VAL[WEB_PORT]}"; then
    die "TCP port ${QWEN4INS_VAL[WEB_PORT]} is already in use by $(port_holder "${QWEN4INS_VAL[WEB_PORT]}"); specify another port with --web-port"
  fi

  # Existing destdir must be empty or a previous installation (uninstall removes it).
  if [[ -d $QWEN4INS_d && ! -e $QWEN4INS_d/$QWEN4INS_MARKER ]] && [[ -n $(ls -A "$QWEN4INS_d") ]]; then
    die "$QWEN4INS_d exists and is not empty; choose another directory"
  fi

  # destdir is the home directory of the service user.
  if id -u "$QWEN4INS_u" >/dev/null 2>&1; then
    QWEN4INS_home=$(getent passwd "$QWEN4INS_u" | cut -d: -f6)
    [[ ${QWEN4INS_home%/} == "$QWEN4INS_d" ]] \
      || die "user $QWEN4INS_u exists and its home directory is ${QWEN4INS_home:-unset}, not $QWEN4INS_d; choose another user name or destdir (or change it with: usermod -d $QWEN4INS_d $QWEN4INS_u)"
  fi

  # GPU driver of the backend.  Drivers are never installed here.
  case $QWEN4INS_b in
    cuda12|cuda13)
      QWEN4INS_major=$(nvidia_driver_major)
      [[ -n $QWEN4INS_major ]] || die "nvidia-smi does not work; install the NVIDIA driver first (e.g. sudo ubuntu-drivers install), reboot and re-run"
      if [[ $QWEN4INS_b == cuda13 && $QWEN4INS_major -lt 580 ]]; then
        warn_continue "CUDA 13.5 needs NVIDIA driver 580 or later (found $QWEN4INS_major); consider --backend cuda12"
      elif [[ $QWEN4INS_b == cuda12 && $QWEN4INS_major -lt 570 ]]; then
        warn_continue "CUDA 12.8 needs NVIDIA driver 570 or later (found $QWEN4INS_major)"
      fi
      if [[ $QWEN4INS_b == cuda13 ]]; then
        while IFS=$'\t' read -r QWEN4INS_pci QWEN4INS_cap; do
          [[ -n $QWEN4INS_pci && ( ${QWEN4INS_VAL[GPUS]} == all || ",${QWEN4INS_VAL[GPUS]}," == *",$QWEN4INS_pci,"* ) ]] || continue
          ((QWEN4INS_cap >= QWEN4INS_CUDA13_MIN_CAP)) \
            || warn_continue "GPU $QWEN4INS_pci has compute capability $((QWEN4INS_cap / 10)).$((QWEN4INS_cap % 10)); CUDA 13 needs $((QWEN4INS_CUDA13_MIN_CAP / 10)).$((QWEN4INS_CUDA13_MIN_CAP % 10)) or higher and llama-server will not start on it; use --backend cuda12"
        done <<<"$(nvidia_compute_caps)"
      fi ;;
    vulkan|rocm)
      [[ -e /dev/dri ]] || warn_continue "no GPU device (/dev/dri) found for the $QWEN4INS_b backend"
      [[ $QWEN4INS_b != rocm || -e /dev/kfd ]] || warn_continue "/dev/kfd not found; the amdgpu kernel driver is needed for ROCm" ;;
  esac

  # Disk space: what is still to download, plus llama.cpp.
  QWEN4INS_need=$(($(missing_download) + QWEN4INS_EXTRA_DISK))
  QWEN4INS_avail=$(($(df --output=avail -k "$(existing_dir "$QWEN4INS_d")" | tail -n1) * 1024))
  if ((QWEN4INS_avail < QWEN4INS_need)); then
    warn_continue "not enough free disk space in $(existing_dir "$QWEN4INS_d"): $(gb "$QWEN4INS_avail") available, about $(gb "$QWEN4INS_need") needed for $QWEN4INS_q"
  fi

  # Memory: the weights without the engram table must fit in the available RAM plus the
  # free memory of the selected GPUs.  The memory of the installed llama-server does not
  # count as in use: its weights are page cache, its other memory is added back.
  QWEN4INS_mem=$(($(awk '/^MemAvailable:/ {print $2}' /proc/meminfo) * 1024))
  QWEN4INS_pid=$(own_pid)
  if [[ -n $QWEN4INS_pid ]]; then
    QWEN4INS_anon=$(awk '/^RssAnon:/ {print $2}' "/proc/$QWEN4INS_pid/status" 2>/dev/null || true)
    [[ ! $QWEN4INS_anon =~ ^[0-9]+$ ]] || QWEN4INS_mem=$((QWEN4INS_mem + QWEN4INS_anon * 1024))
  fi
  if [[ $QWEN4INS_b != cpu ]]; then
    QWEN4INS_devs=$(gpu_devices)
    read -r QWEN4INS_vram QWEN4INS_nsel <<<"$(gpu_free "$QWEN4INS_devs")"
    read -r QWEN4INS_vram_all QWEN4INS_nall <<<"$(gpu_free "$QWEN4INS_devs" all)"
  fi
  QWEN4INS_need=$(($(quant_size "$QWEN4INS_q" weights) + QWEN4INS_EXTRA_MEM))
  if ((QWEN4INS_mem + QWEN4INS_vram < QWEN4INS_need)); then
    QWEN4INS_text="$QWEN4INS_q may not fit in memory: $(gb "$QWEN4INS_mem") of RAM available"
    [[ $QWEN4INS_b == cpu ]] || QWEN4INS_text+=" and $(gb "$QWEN4INS_vram") of GPU memory free"
    QWEN4INS_text+=", about $(gb "$QWEN4INS_need") needed"
    QWEN4INS_others=$(exclusive_units_in_use | paste -sd, -)
    if [[ -n $QWEN4INS_others ]]; then
      # Their memory is freed before the service starts, so this is not a reason to stop.
      warn "$QWEN4INS_text (measured while ${QWEN4INS_others//,/, } still used memory)"
    else
      warn_continue "$QWEN4INS_text; llama-server may not start or may be very slow"
    fi
  fi
  if ((QWEN4INS_nall > QWEN4INS_nsel && QWEN4INS_vram_all > QWEN4INS_vram && QWEN4INS_vram < QWEN4INS_need)); then
    info "$QWEN4INS_nsel of $QWEN4INS_nall GPUs selected; --gpus all lets llama.cpp split the model across all of them ($(gb "$QWEN4INS_vram_all") free in total)"
  fi
}

# ---------------------------------------------------------------- install

install_packages() {
  local QWEN4INS_pkgs="$QWEN4INS_BASE_PACKAGES ${QWEN4INS_BACKEND_PACKAGES[${QWEN4INS_VAL[BACKEND]}]}" QWEN4INS_missing=() QWEN4INS_p
  for QWEN4INS_p in $QWEN4INS_pkgs; do
    [[ $(dpkg-query -W -f='${Status}' "$QWEN4INS_p" 2>/dev/null || true) == "install ok installed" ]] || QWEN4INS_missing+=("$QWEN4INS_p")
  done
  if ((${#QWEN4INS_missing[@]} == 0)); then
    info "Required packages are already installed"
    return 0
  fi
  info "Installing packages: ${QWEN4INS_missing[*]}"
  export DEBIAN_FRONTEND=noninteractive
  apt-get update
  apt-get install -y --no-install-recommends "${QWEN4INS_missing[@]}"
}

# The home directory of the service user is destdir.
ensure_user() {
  local QWEN4INS_u=${QWEN4INS_VAL[USER]}
  if id -u "$QWEN4INS_u" >/dev/null 2>&1; then
    info "Using existing user $QWEN4INS_u"
  else
    info "Creating system user $QWEN4INS_u"
    useradd --system --user-group --no-create-home --home-dir "${QWEN4INS_VAL[DESTDIR]}" --shell /usr/sbin/nologin "$QWEN4INS_u"
  fi
}

# destdir and its files belong to root: llama-server only reads them.
prepare_destdir() {
  install -d -m 0755 "${QWEN4INS_VAL[DESTDIR]}" "${QWEN4INS_VAL[DESTDIR]}/llama.cpp" "${QWEN4INS_VAL[DESTDIR]}/models"
  touch "${QWEN4INS_VAL[DESTDIR]}/$QWEN4INS_MARKER"
}

# download_verified URL DEST SHA256 SIZE: download with resume and verify; reuse a verified file.
download_verified() {
  local QWEN4INS_url=$1 QWEN4INS_dest=$2 QWEN4INS_sha=$3 QWEN4INS_size=$4 QWEN4INS_part="$2.part"
  if [[ -f $QWEN4INS_dest ]]; then
    info "Verifying existing $(basename "$QWEN4INS_dest")"
    if [[ $(stat -c %s "$QWEN4INS_dest") == "$QWEN4INS_size" && $(sha256_of "$QWEN4INS_dest") == "$QWEN4INS_sha" ]]; then
      info "Reusing $(basename "$QWEN4INS_dest")"
      rm -f "$QWEN4INS_part"
      return 0
    fi
    warn "$(basename "$QWEN4INS_dest") does not match the expected checksum; downloading it again"
    rm -f "$QWEN4INS_dest"
  fi
  if [[ -f $QWEN4INS_part ]] && (($(stat -c %s "$QWEN4INS_part") > QWEN4INS_size)); then rm -f "$QWEN4INS_part"; fi
  if [[ ! -f $QWEN4INS_part ]] || (($(stat -c %s "$QWEN4INS_part") < QWEN4INS_size)); then
    info "Downloading $(basename "$QWEN4INS_dest") ($(gb "$QWEN4INS_size"))"
    curl --fail --location --retry 5 --retry-delay 5 --retry-all-errors \
      --continue-at - --output "$QWEN4INS_part" "$QWEN4INS_url" \
      || die "download failed: $QWEN4INS_url (re-run the installer to resume)"
  fi
  info "Verifying $(basename "$QWEN4INS_dest")"
  if [[ $(sha256_of "$QWEN4INS_part") != "$QWEN4INS_sha" ]]; then
    rm -f "$QWEN4INS_part"
    die "checksum mismatch for $(basename "$QWEN4INS_dest"); the file was removed, re-run the installer to retry"
  fi
  mv -f "$QWEN4INS_part" "$QWEN4INS_dest"
}

install_llama() {
  local QWEN4INS_backend=${QWEN4INS_VAL[BACKEND]} QWEN4INS_top="${QWEN4INS_VAL[DESTDIR]}/llama.cpp"
  local QWEN4INS_dir="$QWEN4INS_top/$QWEN4INS_LLAMA_TAG-$QWEN4INS_backend" QWEN4INS_dl="$QWEN4INS_top/.download" QWEN4INS_stamp QWEN4INS_file QWEN4INS_sha QWEN4INS_size
  QWEN4INS_stamp=$(printf '%s\n' "${QWEN4INS_LLAMA_ASSETS[$QWEN4INS_backend]}")
  if [[ -x $QWEN4INS_dir/llama-server && -f $QWEN4INS_dir/.installed && $(<"$QWEN4INS_dir/.installed") == "$QWEN4INS_stamp" ]]; then
    info "llama.cpp $QWEN4INS_LLAMA_TAG ($QWEN4INS_backend) is already installed"
  else
    install -d -m 0755 "$QWEN4INS_dl"
    rm -rf "$QWEN4INS_dir.tmp"
    install -d -m 0755 "$QWEN4INS_dir.tmp"
    while read -r QWEN4INS_file QWEN4INS_sha QWEN4INS_size; do
      [[ -n $QWEN4INS_file ]] || continue
      download_verified "$QWEN4INS_LLAMA_BASE_URL/$QWEN4INS_file" "$QWEN4INS_dl/$QWEN4INS_file" "$QWEN4INS_sha" "$QWEN4INS_size"
      info "Extracting $QWEN4INS_file"
      tar -xzf "$QWEN4INS_dl/$QWEN4INS_file" -C "$QWEN4INS_dir.tmp" --strip-components=1 --no-same-owner
    done <<<"${QWEN4INS_LLAMA_ASSETS[$QWEN4INS_backend]}"
    [[ -x $QWEN4INS_dir.tmp/llama-server ]] || die "llama-server not found in the llama.cpp archive"
    printf '%s\n' "$QWEN4INS_stamp" > "$QWEN4INS_dir.tmp/.installed"
    rm -rf "$QWEN4INS_dir"
    mv "$QWEN4INS_dir.tmp" "$QWEN4INS_dir"
    rm -rf "$QWEN4INS_dl"
  fi
  ln -sfn "$QWEN4INS_LLAMA_TAG-$QWEN4INS_backend" "$QWEN4INS_top/current"
  # Remove builds for other backends.
  local QWEN4INS_other
  for QWEN4INS_other in $QWEN4INS_BACKENDS; do
    [[ $QWEN4INS_other == "$QWEN4INS_backend" ]] || rm -rf "${QWEN4INS_top:?}/$QWEN4INS_LLAMA_TAG-$QWEN4INS_other" "${QWEN4INS_top:?}/$QWEN4INS_LLAMA_TAG-$QWEN4INS_other.tmp"
  done
  # Capture first: with pipefail, "cmd | grep -q" can fail when grep exits early (SIGPIPE).
  local QWEN4INS_ldd
  QWEN4INS_ldd=$(ldd "$QWEN4INS_top/current/llama-server" 2>&1 || true)
  if [[ $QWEN4INS_ldd == *"not found"* ]]; then
    warn "llama-server has missing libraries:"
    grep 'not found' <<<"$QWEN4INS_ldd" >&2 || true
  fi
}

# A reused file may have been put into destdir by hand: make it root's, read-only for others.
own_file() {
  chown root:root "$1"
  chmod 0644 "$1"
}

# Download the GGUF files of the quantization into models/<quant>/ (and the vision
# projector into models/).  The engram table file is the same file for every quantization
# with the same table type: when another quantization already has it, it is hard-linked
# instead of downloaded again (and verified like any existing file).
install_model() {
  local QWEN4INS_dir="${QWEN4INS_VAL[DESTDIR]}/models" QWEN4INS_q=${QWEN4INS_VAL[QUANT]} QWEN4INS_path QWEN4INS_sha QWEN4INS_size QWEN4INS_kind QWEN4INS_src
  install -d -m 0755 "$QWEN4INS_dir/$QWEN4INS_q"
  while read -r QWEN4INS_path QWEN4INS_sha QWEN4INS_size QWEN4INS_kind; do
    if [[ $QWEN4INS_kind == table && ! -e $QWEN4INS_dir/$QWEN4INS_path ]]; then
      QWEN4INS_src=$(table_donor "$QWEN4INS_path" "$QWEN4INS_size")
      if [[ -n $QWEN4INS_src ]] && ln "$QWEN4INS_src" "$QWEN4INS_dir/$QWEN4INS_path" 2>/dev/null; then
        info "Linked the engram table of $(basename "$(dirname "$QWEN4INS_src")") ($(quant_table "$QWEN4INS_q"), $(gb "$QWEN4INS_size")) instead of downloading it again"
      fi
    fi
    download_verified "$QWEN4INS_HF_BASE_URL/$QWEN4INS_path" "$QWEN4INS_dir/$QWEN4INS_path" "$QWEN4INS_sha" "$QWEN4INS_size"
    own_file "$QWEN4INS_dir/$QWEN4INS_path"
  done <<<"$(model_files)"
  if [[ ${QWEN4INS_VAL[VISION]} == yes ]]; then
    read -r QWEN4INS_path QWEN4INS_sha QWEN4INS_size <<<"$QWEN4INS_MMPROJ"
    download_verified "$QWEN4INS_HF_BASE_URL/$QWEN4INS_path" "$QWEN4INS_dir/$QWEN4INS_path" "$QWEN4INS_sha" "$QWEN4INS_size"
    own_file "$QWEN4INS_dir/$QWEN4INS_path"
  fi
}

# llama-server always has an API key.  It is generated once and kept across re-runs, so
# that clients keep working.  llama-server.env is read by systemd (EnvironmentFile) and
# may be read by the service user; nginx-key.conf is included by the nginx site when the
# web page works without the key, and defines $qwen4_bearer.
# shellcheck disable=SC2016
write_key_files() {
  local QWEN4INS_key=""
  install -d -m 0755 "$QWEN4INS_CONF_DIR"
  [[ ! -f $QWEN4INS_ENV_FILE ]] || QWEN4INS_key=$(sed -n 's/^LLAMA_API_KEY=//p;T;q' "$QWEN4INS_ENV_FILE")
  if [[ $QWEN4INS_key =~ ^[0-9a-f]{64}$ ]]; then
    info "Keeping the existing API key"
  else
    info "Generating an API key"
    QWEN4INS_key=$(od -An -tx1 -N32 /dev/urandom | tr -d ' \n')
  fi
  QWEN4INS_API_KEY=$QWEN4INS_key
  ( umask 077
    printf 'LLAMA_API_KEY=%s\n' "$QWEN4INS_key" > "$QWEN4INS_ENV_FILE.tmp"
    printf '# Generated by install-qwen4.sh; changes are overwritten on re-run.\nset $qwen4_bearer "Bearer %s";\n' "$QWEN4INS_key" > "$QWEN4INS_NGINX_KEY_FILE.tmp" )
  chown "root:${QWEN4INS_VAL[USER]}" "$QWEN4INS_ENV_FILE.tmp"
  chmod 0640 "$QWEN4INS_ENV_FILE.tmp"
  chown root:root "$QWEN4INS_NGINX_KEY_FILE.tmp"
  chmod 0600 "$QWEN4INS_NGINX_KEY_FILE.tmp"
  mv -f "$QWEN4INS_ENV_FILE.tmp" "$QWEN4INS_ENV_FILE"
  mv -f "$QWEN4INS_NGINX_KEY_FILE.tmp" "$QWEN4INS_NGINX_KEY_FILE"
}

# Common systemd sandboxing.
hardening() {
  cat <<'EOF'
NoNewPrivileges=yes
ProtectSystem=strict
ProtectHome=read-only
PrivateTmp=yes
ProtectKernelTunables=yes
ProtectKernelModules=yes
ProtectKernelLogs=yes
ProtectControlGroups=yes
ProtectClock=yes
ProtectHostname=yes
RestrictSUIDSGID=yes
RestrictRealtime=yes
RestrictNamespaces=yes
LockPersonality=yes
SystemCallArchitectures=native
RestrictAddressFamilies=AF_UNIX AF_INET AF_INET6 AF_NETLINK
EOF
}

# Print the options of llama-server after --host.
#   Engram: --lazy-mode on reads the rows of per_layer_token_embd from the disk on demand
#   (needs mmap).  "-ot per_layer_token_embd=CPU", which Unsloth's examples add, is not
#   used: lazy mode already keeps the table off the GPU, and any -ot makes --fit give up
#   ("tensor_buft_overrides already set by user"), after which llama-server tries to put
#   the whole model on the GPU.
#   Context: without -c, llama-server uses the model maximum and --fit reduces it, down to
#   --fit-ctx, when it does not fit in the memory.
#   Sampling: the values Qwen recommends for the thinking mode.  --reasoning-effort is not
#   given: with a server-wide level, the chat template of Qwen4 refuses every request that
#   sends enable_thinking=false (HTTP 500), which the chat page does for "Off".
llama_options() {
  local QWEN4INS_d=${QWEN4INS_VAL[DESTDIR]} QWEN4INS_o
  if [[ ${QWEN4INS_VAL[CTX_SIZE]} == auto ]]; then
    QWEN4INS_o="--fit-ctx $QWEN4INS_FIT_CTX"
  else
    QWEN4INS_o="-c ${QWEN4INS_VAL[CTX_SIZE]}"
  fi
  QWEN4INS_o+=" --jinja --alias $QWEN4INS_MODEL_ALIAS --load-mode mmap --lazy-mode on"
  if [[ " $QWEN4INS_LOOPING_QUANTS " == *" ${QWEN4INS_VAL[QUANT]} "* ]]; then
    QWEN4INS_o+=" --temp 1.0 --top-p 0.95 --top-k 20 --min-p 0.01 --presence-penalty 1.5"
  else
    QWEN4INS_o+=" --temp 1.0 --top-p 0.95 --top-k 20 --min-p 0.0"
  fi
  [[ ${QWEN4INS_VAL[KV]} == f16 ]] || QWEN4INS_o+=" -ctk ${QWEN4INS_VAL[KV]} -ctv ${QWEN4INS_VAL[KV]}"
  [[ ${QWEN4INS_VAL[MTP]} != yes ]] || QWEN4INS_o+=" --spec-type draft-mtp --spec-draft-n-max 2"
  [[ ${QWEN4INS_VAL[VISION]} != yes ]] || QWEN4INS_o+=" --mmproj $QWEN4INS_d/models/${QWEN4INS_MMPROJ%% *}"
  echo "$QWEN4INS_o"
}

# nginx is shared with other sites: nginx.conf is not touched, so find out which group
# its workers run in ("user USER [GROUP];", GROUP defaults to USER) and give that group
# access to the socket of llama-server (see write_unit).  Sets QWEN4INS_NGINX_GROUP.
detect_nginx_group() {
  local QWEN4INS_conf QWEN4INS_line QWEN4INS_user="" QWEN4INS_group="" QWEN4INS_rest=""
  # nginx -T fails if the configuration is invalid (e.g. a stale address in a site).
  QWEN4INS_conf=$(nginx -T 2>/dev/null) || QWEN4INS_conf=$(cat /etc/nginx/nginx.conf 2>/dev/null) || QWEN4INS_conf=""
  QWEN4INS_line=$(sed -n 's/^[[:space:]]*user[[:space:]]\+\([^;#]*\);.*/\1/p;T;q' <<<"$QWEN4INS_conf")
  read -r QWEN4INS_user QWEN4INS_group QWEN4INS_rest <<<"$QWEN4INS_line" || true
  if [[ -z $QWEN4INS_user ]]; then
    warn "could not find the \"user\" directive of nginx; assuming group $QWEN4INS_NGINX_GROUP"
    return 0
  fi
  QWEN4INS_NGINX_GROUP=${QWEN4INS_group:-$QWEN4INS_user}
  getent group "$QWEN4INS_NGINX_GROUP" >/dev/null \
    || die "nginx is configured to run in group $QWEN4INS_NGINX_GROUP, which does not exist (see the \"user\" directive in /etc/nginx/nginx.conf)"
  [[ $QWEN4INS_NGINX_GROUP == www-data ]] || info "nginx runs in group $QWEN4INS_NGINX_GROUP; the socket of llama-server is made accessible to it"
}

write_unit() {
  local QWEN4INS_u=${QWEN4INS_VAL[USER]} QWEN4INS_d=${QWEN4INS_VAL[DESTDIR]} QWEN4INS_groups="" QWEN4INS_g QWEN4INS_gpu_env
  if [[ ${QWEN4INS_VAL[BACKEND]} != cpu ]]; then
    for QWEN4INS_g in video render; do getent group "$QWEN4INS_g" >/dev/null && QWEN4INS_groups+=" $QWEN4INS_g"; done
  fi
  QWEN4INS_groups+=" $QWEN4INS_NGINX_GROUP"
  QWEN4INS_gpu_env=$(gpu_environment)
  info "Writing the systemd unit"

  # llama-server listens on the UNIX socket only (--host with a path, no TCP port), and
  # always with the API key, which reaches it through its environment (LLAMA_API_KEY),
  # never through the command line.
  # Socket: llama-server creates it with the umask of the unit (0007: owner and group may
  # connect) and in the group of the service user.  The last ExecStartPost gives it to the
  # group of the nginx workers, which the service user can do because that group is one of
  # its SupplementaryGroups.  So the service user, the nginx workers and root can connect,
  # nobody else, although everybody can enter the runtime directory.  (The directory itself
  # cannot be given to another group: systemd sets its owner, group and mode again before
  # every command of the unit.)
  # ExecStartPost keeps the unit "activating" until the model is loaded (/health returns
  # 200), so that "systemctl start" returns, and units ordered After= this one start, only
  # when llama-server has taken its memory.  systemd waits for ExecStartPost even after the
  # main process exited, hence the check of \$MAINPID.  "%%" is a literal "%" in a unit file.
  # After= the llama-server of plamo-3-translate: --fit sizes the context and the part of
  # the model on the GPU from the memory that is free at the start, so that unit, which is
  # "activating" until its model is loaded, comes first.  Conflicts= the three heavy
  # services: starting one stops the other.  Both are ignored when those units are not
  # installed.
  cat > "$QWEN4INS_UNIT_DIR/$QWEN4INS_UNIT" <<EOF
# Generated by install-qwen4.sh; changes are overwritten on re-run.
[Unit]
Description=$QWEN4INS_MODEL_NAME llama-server
After=network-online.target $QWEN4INS_PLAMO_UNIT
Wants=network-online.target
Conflicts=$QWEN4INS_EXCLUSIVE_UNITS

[Service]
Type=simple
User=$QWEN4INS_u
Group=$QWEN4INS_u
${QWEN4INS_groups:+SupplementaryGroups=${QWEN4INS_groups# }
}EnvironmentFile=$QWEN4INS_ENV_FILE
Environment=XDG_CACHE_HOME=/var/cache/$QWEN4INS_APP_NAME
${QWEN4INS_gpu_env:+$QWEN4INS_gpu_env
}CacheDirectory=$QWEN4INS_APP_NAME
RuntimeDirectory=$QWEN4INS_APP_NAME-llama
RuntimeDirectoryMode=0755
UMask=0007
ExecStartPre=/usr/bin/rm -f $QWEN4INS_SOCKET
ExecStart=$QWEN4INS_d/llama.cpp/current/llama-server --model $QWEN4INS_d/models/$(first_gguf) --host $QWEN4INS_SOCKET $(llama_options)
ExecStartPost=/bin/sh -c 'while kill -0 "\$MAINPID" 2>/dev/null; do [ "\$(/usr/bin/curl -s -o /dev/null -w %%{http_code} --max-time 5 --unix-socket $QWEN4INS_SOCKET http://localhost/health)" = 200 ] && exit 0; sleep 1; done; echo "llama-server exited before the model was loaded" >&2; exit 1'
ExecStartPost=/usr/bin/chgrp $QWEN4INS_NGINX_GROUP $QWEN4INS_SOCKET
Restart=on-failure
RestartSec=5
TimeoutStartSec=infinity
$(hardening)

[Install]
WantedBy=multi-user.target
EOF
  chmod 0644 "$QWEN4INS_UNIT_DIR/$QWEN4INS_UNIT"
}

# Print the nginx site.  Every request is passed on to llama-server, which always demands
# the API key (except for /health and the files of the chat page): coding agents and all
# other clients must send it.  Unless --web-api-key is given, nginx adds the key to the
# requests of the chat page, which it recognises by what a browser sends when a page asks
# its own server for something:
#   Sec-Fetch-Site: same-origin          (browsers send Sec-Fetch-* only to HTTPS and localhost)
#   or an Origin equal to the Host       (sent with POST requests)
#   or no Origin and a Referer on Host   (GET requests)
# A page of another site does not get the key.  Other clients can forge these headers.
# llama-server takes the key from Authorization first, so X-Api-Key needs no handling.
# shellcheck disable=SC2016
nginx_site() {
  local QWEN4INS_port=${QWEN4INS_VAL[WEB_PORT]} QWEN4INS_web=${QWEN4INS_VAL[WEB_API_KEY]} QWEN4INS_listen QWEN4INS_a
  if [[ ${QWEN4INS_VAL[INTERFACES]} == all ]]; then
    QWEN4INS_listen="    listen $QWEN4INS_port;"
    [[ ! -e /proc/net/if_inet6 ]] || QWEN4INS_listen+=$'\n'"    listen [::]:$QWEN4INS_port;"
  else
    QWEN4INS_listen="    listen 127.0.0.1:$QWEN4INS_port;"
    [[ ! -e /proc/net/if_inet6 ]] || QWEN4INS_listen+=$'\n'"    listen [::1]:$QWEN4INS_port;"
    while read -r QWEN4INS_a; do
      [[ -n $QWEN4INS_a ]] || continue
      if [[ $QWEN4INS_a == *:* ]]; then QWEN4INS_listen+=$'\n'"    listen [$QWEN4INS_a]:$QWEN4INS_port;"
      else QWEN4INS_listen+=$'\n'"    listen $QWEN4INS_a:$QWEN4INS_port;"; fi
    done <<<"$(listen_addresses)"
  fi

  echo "# Generated by install-qwen4.sh; changes are overwritten on re-run."
  echo "# API key: web page $(key_label "$QWEN4INS_web"), agents and all other clients required."
  if [[ $QWEN4INS_web != yes ]]; then
    cat <<'EOF'

# 1 = the request comes from the chat page of this site.
map "$http_sec_fetch_site|$http_origin|$http_host|$http_referer" $qwen4_from_page {
    default 0;
    "~^same-origin\|" 1;
    "~^\|https?://([^|/]+)\|\1\|" 1;
    "~^\|\|([^|/]+)\|https?://\1/" 1;
}
# The Authorization header for llama-server: the API key for the chat page, otherwise
# what the client sent.
map $qwen4_from_page $qwen4_authorization {
    default $http_authorization;
    1 $qwen4_bearer;
}
EOF
  fi
  cat <<EOF

server {
$QWEN4INS_listen
    server_name _;

    # Pictures are sent inline.
    client_max_body_size 256m;
    # Streamed answers; long generations (llama-server's own timeout is 3600 seconds).
    proxy_buffering off;
    proxy_read_timeout 3660s;
    proxy_send_timeout 3660s;
    proxy_http_version 1.1;
    proxy_set_header Connection "";
    proxy_set_header Host \$http_host;
EOF
  if [[ $QWEN4INS_web != yes ]]; then
    cat <<EOF

    # Defines \$qwen4_bearer ("Bearer <API key>"); readable by root only.
    include $QWEN4INS_NGINX_KEY_FILE;
    proxy_set_header Authorization \$qwen4_authorization;
EOF
  fi
  cat <<EOF

    # llama-server: the chat page, /health and both APIs.
    location / {
        proxy_pass http://unix:$QWEN4INS_SOCKET;
    }
}
EOF
}

# Only our own site file is written.  If nginx rejects the result, the previous state is
# restored, so that a broken site of ours never blocks reloads for the other sites.
write_nginx() {
  local QWEN4INS_backup="" QWEN4INS_had_link=no QWEN4INS_out
  [[ -e $QWEN4INS_NGINX_LINK || -L $QWEN4INS_NGINX_LINK ]] && QWEN4INS_had_link=yes
  if [[ -f $QWEN4INS_NGINX_SITE ]]; then
    QWEN4INS_backup=$(mktemp "$QWEN4INS_NGINX_SITE.XXXXXX")
    cp -p "$QWEN4INS_NGINX_SITE" "$QWEN4INS_backup"
  fi
  info "Writing nginx site configuration"
  nginx_site > "$QWEN4INS_NGINX_SITE"
  chmod 0644 "$QWEN4INS_NGINX_SITE"
  ln -sfn "$QWEN4INS_NGINX_SITE" "$QWEN4INS_NGINX_LINK"
  if QWEN4INS_out=$(nginx -t 2>&1); then
    [[ -z $QWEN4INS_backup ]] || rm -f "$QWEN4INS_backup"
    return 0
  fi
  printf '%s\n' "$QWEN4INS_out" >&2
  if [[ -n $QWEN4INS_backup ]]; then
    mv -f "$QWEN4INS_backup" "$QWEN4INS_NGINX_SITE"
  else
    rm -f "$QWEN4INS_NGINX_SITE"
  fi
  [[ $QWEN4INS_had_link == yes ]] || rm -f "$QWEN4INS_NGINX_LINK"
  if nginx -t >/dev/null 2>&1; then
    die "nginx rejected the new site configuration (see above); the previous nginx configuration was restored"
  fi
  die "nginx configuration test failed (see above), also without the changes of this installer; fix the nginx configuration and re-run"
}

# unit_in_use UNIT: is a unit of another installer running, starting, waiting for its
# automatic restart, or enabled at boot?
unit_in_use() {
  service_exists "$1" || return 1
  if systemctl is-enabled --quiet "$1" 2>/dev/null; then return 0; fi
  case $(systemctl show -p ActiveState --value "$1" 2>/dev/null || true) in
    ""|inactive|failed) return 1 ;;
  esac
  return 0
}

# Print the units of the other installers that are in use, one per line.
exclusive_units_in_use() {
  local QWEN4INS_x
  for QWEN4INS_x in $QWEN4INS_EXCLUSIVE_UNITS; do
    if unit_in_use "$QWEN4INS_x"; then echo "$QWEN4INS_x"; fi
  done
}

# deepseek-maya, glm-maya and qwen-strata are not meant to run at the same time as this
# service: each needs a GPU and most of the RAM.  Conflicts= would stop a running one when
# this unit starts, but would leave it enabled at boot, and the GPU probe below is not a
# start of this unit; so they are stopped and disabled here.  --uninstall prints how to
# enable them again.  Their files are never touched.
disable_exclusive_units() {
  local QWEN4INS_x
  for QWEN4INS_x in $QWEN4INS_EXCLUSIVE_UNITS; do
    unit_in_use "$QWEN4INS_x" || continue
    info "Stopping and disabling $QWEN4INS_x (it does not run together with $QWEN4INS_UNIT)"
    systemctl disable --now "$QWEN4INS_x" || die "cannot stop $QWEN4INS_x"
  done
}

start_services() {
  info "Starting services"
  systemctl daemon-reload
  systemctl enable "$QWEN4INS_UNIT"
  # The start job of the unit ends only when the model is loaded (ExecStartPost), so it is
  # not waited for here: wait_health does that, with a time limit.  Stopping first makes
  # sure that wait_health does not get an answer from the previous llama-server.
  systemctl stop "$QWEN4INS_UNIT"
  systemctl reset-failed "$QWEN4INS_UNIT" 2>/dev/null || true
  disable_exclusive_units
  probe_gpus
  if [[ $(systemctl show -p ActiveState --value "$QWEN4INS_PLAMO_UNIT" 2>/dev/null || true) == activating ]]; then
    info "$QWEN4INS_PLAMO_UNIT is still loading its model; $QWEN4INS_UNIT is started when it has finished"
  fi
  systemctl start --no-block "$QWEN4INS_UNIT"
  # nginx is shared with other sites: reload instead of restart, and change its state
  # (enabled / running) only when needed, telling the administrator about it.  It answers
  # 502 until llama-server has created its socket.
  if ! systemctl is-enabled --quiet nginx.service 2>/dev/null; then
    warn "nginx.service was not enabled; enabling it (it will serve all enabled sites at boot)"
    systemctl enable nginx.service
  fi
  if systemctl is-active --quiet nginx.service; then
    systemctl reload nginx.service
  else
    warn "nginx.service was not running; starting it (it serves all enabled sites)"
    systemctl start nginx.service || {
      journalctl -u nginx.service -n 30 --no-pager >&2 || true
      die "failed to start nginx.service"
    }
  fi
}

# --------------------------------------------------------------------- ufw

ufw_active() {
  local QWEN4INS_status
  command -v ufw >/dev/null 2>&1 || return 1
  QWEN4INS_status=$(ufw status 2>/dev/null) || return 1
  grep -q '^Status: active$' <<<"$QWEN4INS_status"
}

# Print the ufw rules needed for the web server: PORT, or PORT@INTERFACE when the
# interfaces are restricted.  llama-server itself has no TCP port.
ufw_wanted_rules() {
  local QWEN4INS_ifc QWEN4INS_p=${QWEN4INS_VAL[WEB_PORT]}
  if [[ ${QWEN4INS_VAL[INTERFACES]} == all ]]; then
    echo "$QWEN4INS_p"
  else
    for QWEN4INS_ifc in ${QWEN4INS_VAL[INTERFACES]//,/ }; do echo "$QWEN4INS_p@$QWEN4INS_ifc"; done
  fi
}

# Print the wanted rules that ufw does not allow yet (a rule for all interfaces covers
# every interface).
ufw_closed_ports() {
  local QWEN4INS_status QWEN4INS_r QWEN4INS_p QWEN4INS_ifc
  QWEN4INS_status=$(ufw status 2>/dev/null || true)
  while read -r QWEN4INS_r; do
    [[ -n $QWEN4INS_r ]] || continue
    QWEN4INS_p=${QWEN4INS_r%%@*}
    grep -Eq "^$QWEN4INS_p(/tcp)?[[:space:]]+ALLOW" <<<"$QWEN4INS_status" && continue
    if [[ $QWEN4INS_r == *@* ]]; then
      QWEN4INS_ifc=${QWEN4INS_r#*@}
      grep -Eq "^$QWEN4INS_p(/tcp)? on ${QWEN4INS_ifc//./\\.}[[:space:]]+ALLOW" <<<"$QWEN4INS_status" && continue
    fi
    echo "$QWEN4INS_r"
  done <<<"$(ufw_wanted_rules)"
}

# Human-readable form of rules: "8080/tcp, 8080/tcp on bond0".
ufw_rules_text() {
  local QWEN4INS_r QWEN4INS_text=""
  for QWEN4INS_r in "$@"; do
    if [[ $QWEN4INS_r == *@* ]]; then QWEN4INS_text+="${QWEN4INS_text:+, }${QWEN4INS_r%%@*}/tcp on ${QWEN4INS_r#*@}"
    else QWEN4INS_text+="${QWEN4INS_text:+, }$QWEN4INS_r/tcp"; fi
  done
  echo "$QWEN4INS_text"
}

# ufw arguments for a rule (used with "ufw" and "ufw delete").
ufw_rule_args() {
  if [[ $1 == *@* ]]; then
    echo "allow in on ${1#*@} to any port ${1%%@*} proto tcp"
  else
    echo "allow ${1}/tcp"
  fi
}

# Ask about ufw together with the other questions.  configure_ufw asks again only if
# this was not answered (e.g. ufw was enabled after the questions).
prompt_ufw() {
  local QWEN4INS_ports
  [[ -z $QWEN4INS_OPEN_PORTS && $QWEN4INS_INTERACTIVE == yes && $QWEN4INS_ASSUME_YES != yes ]] || return 0
  ufw_active || return 0
  QWEN4INS_ports=$(ufw_closed_ports | paste -sd' ' -)
  [[ -n $QWEN4INS_ports ]] || return 0
  # shellcheck disable=SC2086
  if confirm "ufw is active. Allow incoming $(ufw_rules_text $QWEN4INS_ports)?"; then
    QWEN4INS_OPEN_PORTS=yes
  else
    QWEN4INS_OPEN_PORTS=no
  fi
}

ufw_label() {
  local QWEN4INS_ports
  if ! ufw_active; then echo "no (ufw is not active)"; return 0; fi
  QWEN4INS_ports=$(ufw_closed_ports | paste -sd' ' -)
  # shellcheck disable=SC2086
  QWEN4INS_ports=$(ufw_rules_text $QWEN4INS_ports)
  if [[ -z $QWEN4INS_ports ]]; then echo "no (already allowed)"
  elif [[ $QWEN4INS_OPEN_PORTS == yes || ( -z $QWEN4INS_OPEN_PORTS && $QWEN4INS_ASSUME_YES == yes ) ]]; then echo "yes ($QWEN4INS_ports)"
  elif [[ $QWEN4INS_OPEN_PORTS == no ]]; then echo "no ($QWEN4INS_ports stays closed)"
  else echo "ask later ($QWEN4INS_ports)"
  fi
}

configure_ufw() {
  local QWEN4INS_ports QWEN4INS_p QWEN4INS_wanted QWEN4INS_kept=""
  QWEN4INS_UFW_RULES=${QWEN4INS_SAVED[UFW_RULES]:-}
  ufw_active || return 0
  # Remove rules this installer added earlier that are no longer wanted (another port,
  # or a rule for all interfaces after restricting the interfaces).
  QWEN4INS_wanted=" $(ufw_wanted_rules | paste -sd' ' -) "
  for QWEN4INS_p in $QWEN4INS_UFW_RULES; do
    if [[ $QWEN4INS_wanted == *" $QWEN4INS_p "* ]]; then
      QWEN4INS_kept+="${QWEN4INS_kept:+ }$QWEN4INS_p"
    else
      # shellcheck disable=SC2046
      ufw delete $(ufw_rule_args "$QWEN4INS_p") >/dev/null 2>&1 || true
      info "Removed the ufw rule for $(ufw_rules_text "$QWEN4INS_p") added by a previous installation"
    fi
  done
  QWEN4INS_UFW_RULES=$QWEN4INS_kept
  QWEN4INS_ports=$(ufw_closed_ports | paste -sd' ' -)
  if [[ -z $QWEN4INS_ports ]]; then
    info "ufw already allows the web server port"
    return 0
  fi
  # shellcheck disable=SC2086
  if [[ $QWEN4INS_OPEN_PORTS == yes ]] ||
     { [[ -z $QWEN4INS_OPEN_PORTS ]] && confirm "ufw is active. Allow incoming $(ufw_rules_text $QWEN4INS_ports)?"; }; then
    for QWEN4INS_p in $QWEN4INS_ports; do
      # shellcheck disable=SC2046
      ufw $(ufw_rule_args "$QWEN4INS_p") comment "$QWEN4INS_APP_NAME" >/dev/null
      [[ " $QWEN4INS_UFW_RULES " == *" $QWEN4INS_p "* ]] || QWEN4INS_UFW_RULES=${QWEN4INS_UFW_RULES:+$QWEN4INS_UFW_RULES }$QWEN4INS_p
    done
    # shellcheck disable=SC2086
    info "Allowed $(ufw_rules_text $QWEN4INS_ports) in ufw"
  else
    # shellcheck disable=SC2086
    warn "ufw is active and $(ufw_rules_text $QWEN4INS_ports) was not allowed; other hosts cannot connect"
  fi
}

save_config() {
  local QWEN4INS_key
  install -d -m 0755 "$QWEN4INS_CONF_DIR"
  {
    echo "# Written by install-qwen4.sh; used as defaults on re-run and by --uninstall."
    for QWEN4INS_key in $QWEN4INS_KEYS; do printf "%s='%s'\n" "$QWEN4INS_key" "${QWEN4INS_VAL[$QWEN4INS_key]}"; done
    printf "UFW_RULES='%s'\n" "$QWEN4INS_UFW_RULES"
  } > "$QWEN4INS_CONF_FILE.tmp"
  chmod 0644 "$QWEN4INS_CONF_FILE.tmp"
  mv -f "$QWEN4INS_CONF_FILE.tmp" "$QWEN4INS_CONF_FILE"
}

# -------------------------------------------------------------------- tests

# api_curl [curl options...] URL: curl with the API key.  The key is given to curl on
# standard input, not on its command line.
api_curl() {
  curl --config - "$@" <<<"header = \"Authorization: Bearer $QWEN4INS_API_KEY\""
}

unit_prop() { systemctl show -p "$1" --value "$QWEN4INS_UNIT" 2>/dev/null || true; }

# llama-server creates its socket only when the model is loaded.  It is asked through the
# socket, not through nginx, so that a problem of nginx is not taken for one of llama-server.
wait_health() {
  local QWEN4INS_limit=$QWEN4INS_HEALTH_TIMEOUT QWEN4INS_start QWEN4INS_code QWEN4INS_active QWEN4INS_props QWEN4INS_queued=0
  info "Waiting for llama-server to load the model (up to ${QWEN4INS_limit}s)"
  QWEN4INS_start=$SECONDS
  while :; do
    QWEN4INS_code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 --unix-socket "$QWEN4INS_SOCKET" http://localhost/health || true)
    [[ $QWEN4INS_code == 200 ]] && break
    QWEN4INS_active=$(unit_prop ActiveState)
    if [[ $QWEN4INS_active == inactive && -n $(unit_prop Job) && $(unit_prop NRestarts) == 0 ]]; then
      # The start job is queued behind a unit this one is ordered after (plamo-3-translate
      # loading its model).  The time limit counts from the actual start.
      QWEN4INS_queued=$((QWEN4INS_queued + 1))
      ((QWEN4INS_queued != 3)) || info "$QWEN4INS_UNIT is waiting for the units it is ordered after"
      QWEN4INS_start=$SECONDS
      sleep 2
      continue
    fi
    # The unit is "activating" until the model is loaded (ExecStartPost).  Restart=on-failure
    # would hide a crash: any restart (also a scheduled one, which is "activating" too) or
    # other state is a failure.
    if [[ ! $QWEN4INS_active =~ ^(active|activating)$ || $(unit_prop NRestarts) != 0 || $(unit_prop SubState) == auto-restart ]]; then
      journalctl -u "$QWEN4INS_UNIT" -n 40 --no-pager >&2 || true
      die "llama-server is not running (see journalctl -u $QWEN4INS_UNIT)"
    fi
    if ((SECONDS - QWEN4INS_start > QWEN4INS_limit)); then
      journalctl -u "$QWEN4INS_UNIT" -n 40 --no-pager >&2 || true
      die "llama-server did not become ready within ${QWEN4INS_limit}s (last HTTP status: ${QWEN4INS_code:-none})"
    fi
    sleep 1
  done
  # ExecStartPost polls /health once per second; let the unit become "active".
  for _ in 1 2 3 4 5 6 7 8 9 10; do
    [[ $(unit_prop ActiveState) != active ]] || break
    sleep 1
  done
  [[ $(unit_prop ActiveState) == active ]] \
    || warn "$QWEN4INS_UNIT is still \"$(unit_prop ActiveState)\" although llama-server answers (see journalctl -u $QWEN4INS_UNIT)"
  info "llama-server is ready ($((SECONDS - QWEN4INS_start))s)"
  QWEN4INS_props=$(api_curl -s --max-time 10 --unix-socket "$QWEN4INS_SOCKET" http://localhost/props || true)
  QWEN4INS_N_CTX=$(grep -o '"n_ctx":[0-9]*' <<<"$QWEN4INS_props" | sed -n '1{s/.*://p}' || true)
  QWEN4INS_N_SLOTS=$(grep -o '"total_slots":[0-9]*' <<<"$QWEN4INS_props" | sed -n '1{s/.*://p}' || true)
  info "Context size: ${QWEN4INS_N_CTX:-unknown} tokens, shared by ${QWEN4INS_N_SLOTS:-?} slot(s)"
  report_gpus
}

# Find the GPUs llama-server uses, for report_gpus.  llama-server logs them ("using device
# <name> (<description>) (<PCI address>) - <N> MiB free") only with -lv 4, which is too noisy
# for the service.  So llama-server is run here once with -lv 4 as a transient unit with the
# user, groups and environment of the unit, and stopped when it begins to load the tensors:
# the lines come before that.  It listens on a UNIX socket of its own, offloads nothing
# (-ngl 0, -fit off) and runs while the unit is stopped, so it does not need free GPU
# memory beyond what the backend takes to initialize.
probe_gpus() {
  local QWEN4INS_unit="$QWEN4INS_APP_NAME-gpu-probe.service" QWEN4INS_d=${QWEN4INS_VAL[DESTDIR]}
  local QWEN4INS_p QWEN4INS_props=()
  QWEN4INS_GPU_LINES=""
  [[ ${QWEN4INS_VAL[BACKEND]} != cpu ]] || return 0
  for QWEN4INS_p in User Group SupplementaryGroups Environment; do
    QWEN4INS_props+=(-p "$QWEN4INS_p=$(systemctl show -p "$QWEN4INS_p" --value "$QWEN4INS_UNIT")")
  done
  systemctl stop "$QWEN4INS_unit" 2>/dev/null || true
  systemctl reset-failed "$QWEN4INS_unit" 2>/dev/null || true
  # llama-server ignores SIGPIPE, hence the explicit stop; RuntimeMaxSec is the safety net
  # in case the log format changes and sed never quits.
  QWEN4INS_GPU_LINES=$(systemd-run --quiet --collect --pipe --wait --unit "$QWEN4INS_unit" \
      "${QWEN4INS_props[@]}" -p "CacheDirectory=$QWEN4INS_APP_NAME" \
      -p "RuntimeDirectory=$QWEN4INS_APP_NAME-gpu-probe" -p RuntimeDirectoryMode=0750 -p RuntimeMaxSec=120 \
      "$QWEN4INS_d/llama.cpp/current/llama-server" --model "$QWEN4INS_d/models/$(first_gguf)" \
      --host "/run/$QWEN4INS_APP_NAME-gpu-probe/probe.sock" -lv 4 -ngl 0 -fit off -c 512 --no-warmup \
      --load-mode mmap --lazy-mode on </dev/null 2>&1 \
    | { sed -n 's/.*\(using device .*\)/\1/p; /load_tensors:/q'; systemctl stop "$QWEN4INS_unit" 2>/dev/null; }) || true
}

# Show the GPUs llama-server uses (found by probe_gpus) and compare them with the selection.
report_gpus() {
  local QWEN4INS_lines=$QWEN4INS_GPU_LINES QWEN4INS_line QWEN4INS_used QWEN4INS_expected
  [[ ${QWEN4INS_VAL[BACKEND]} != cpu ]] || return 0
  if [[ -z $QWEN4INS_lines ]]; then
    warn "llama-server does not find any GPU with the ${QWEN4INS_VAL[BACKEND]} backend (no \"using device\" in a test run with -lv 4); it runs on the CPU"
    return 0
  fi
  while IFS= read -r QWEN4INS_line; do info "llama-server is $QWEN4INS_line"; done <<<"$QWEN4INS_lines"
  gpus_restricted || return 0
  QWEN4INS_used=$(sed -nE 's/.*\(([0-9a-f]{4}:[0-9a-f]{2}:[0-9a-f]{2}\.[0-7])\) - .*/\1/p' <<<"$QWEN4INS_lines" | sort -u | paste -sd, -)
  QWEN4INS_expected=$(tr , '\n' <<<"${QWEN4INS_VAL[GPUS]}" | sort -u | paste -sd, -)
  [[ $QWEN4INS_used == "$QWEN4INS_expected" ]] \
    || warn "llama-server uses GPU(s) ${QWEN4INS_used:-unknown}, but ${QWEN4INS_expected//,/, } were selected"
}

# http_code URL [curl options...]: print the HTTP status of a GET.
http_code() {
  local QWEN4INS_url=$1
  shift
  curl -s -o /dev/null -w '%{http_code}' --max-time 20 "$@" "$QWEN4INS_url" || true
}

# expect_code DESCRIPTION EXPECTED CODE
expect_code() {
  [[ $3 == "$2" ]] || die "test failed: $1: HTTP ${3:-none}, expected $2"
  info "Test passed: $1 (HTTP $3)"
}

# chat_test DESCRIPTION PATH BODY PATTERN [page]: POST a short request through the web
# server and check that the answer is HTTP 200 and matches PATTERN.  The request carries
# the API key, or, with "page", what the chat page sends instead (an Origin equal to the
# Host).
chat_test() {
  local QWEN4INS_base="http://127.0.0.1:${QWEN4INS_VAL[WEB_PORT]}" QWEN4INS_out QWEN4INS_code
  if [[ ${5:-} == page ]]; then
    QWEN4INS_out=$(curl -s -w '\n%{http_code}' --max-time 600 -H 'Content-Type: application/json' -H "Origin: $QWEN4INS_base" -d "$3" \
      "$QWEN4INS_base$2") || die "cannot connect to the web server on port ${QWEN4INS_VAL[WEB_PORT]}"
  else
    QWEN4INS_out=$(api_curl -s -w '\n%{http_code}' --max-time 600 -H 'Content-Type: application/json' -d "$3" \
      "$QWEN4INS_base$2") || die "cannot connect to the web server on port ${QWEN4INS_VAL[WEB_PORT]}"
  fi
  QWEN4INS_code=${QWEN4INS_out##*$'\n'}; QWEN4INS_out=${QWEN4INS_out%$'\n'*}
  [[ $QWEN4INS_code == 200 ]] || die "test failed: $1: HTTP $QWEN4INS_code: ${QWEN4INS_out:0:500}"
  [[ $QWEN4INS_out =~ $4 ]] || die "test failed: $1: unexpected answer: ${QWEN4INS_out:0:500}"
  info "Test passed: $1 (HTTP 200)"
}

smoke_test() {
  local QWEN4INS_base="http://127.0.0.1:${QWEN4INS_VAL[WEB_PORT]}" QWEN4INS_ask QWEN4INS_want
  wait_health
  info "Testing through the web server (port ${QWEN4INS_VAL[WEB_PORT]})"
  expect_code "/health" 200 "$(http_code "$QWEN4INS_base/health")"
  # The chat page is served compressed only.
  expect_code "chat page" 200 "$(http_code "$QWEN4INS_base/" --compressed)"
  expect_code "a request without the API key is refused" 401 "$(http_code "$QWEN4INS_base/v1/models")"
  expect_code "a request with the API key is accepted" 200 "$(api_curl -s -o /dev/null -w '%{http_code}' --max-time 20 "$QWEN4INS_base/v1/models" || true)"
  # What a browser sends when the chat page asks its own server, and when a page of another
  # site asks this server.
  QWEN4INS_want=200; [[ ${QWEN4INS_VAL[WEB_API_KEY]} != yes ]] || QWEN4INS_want=401
  expect_code "a request of the chat page without the API key (web page: $(key_label "${QWEN4INS_VAL[WEB_API_KEY]}"))" "$QWEN4INS_want" \
    "$(http_code "$QWEN4INS_base/props" -H "Referer: $QWEN4INS_base/")"
  expect_code "a request of another site's page without the API key is refused" 401 \
    "$(http_code "$QWEN4INS_base/props" -H "Origin: http://other.invalid" -H "Referer: http://other.invalid/")"
  # The model thinks first, so a short answer may consist of thinking only: both count.
  QWEN4INS_ask="\"model\": \"$QWEN4INS_MODEL_ALIAS\", \"messages\": [{\"role\": \"user\", \"content\": \"Say hello.\"}], \"max_tokens\": 64"
  info "Requesting a short chat through both APIs with the API key"
  chat_test "OpenAI-compatible API (/v1/chat/completions)" /v1/chat/completions "{$QWEN4INS_ask}" '"(content|reasoning_content)":"[^"]'
  chat_test "Anthropic-compatible API (/v1/messages)" /v1/messages "{$QWEN4INS_ask}" '"(text|thinking)":"[^"]'
  if [[ ${QWEN4INS_VAL[WEB_API_KEY]} != yes ]]; then
    info "Requesting a short chat as the chat page does (without the API key)"
    chat_test "chat of the web page (/v1/chat/completions)" /v1/chat/completions "{$QWEN4INS_ask}" '"(content|reasoning_content)":"[^"]' page
  fi
}

# Print the bytes that deleting a directory or file would free (files that are hard links
# to files elsewhere are not freed).
freed_bytes() {
  find "$1" -type f -links 1 -printf '%s\n' 2>/dev/null | awk '{s += $1} END {printf "%.0f\n", s}'
}

# Offer to delete the GGUF files that are no longer used: other quantizations, and the
# vision projector without --vision.  An engram table shared with the current
# quantization is a hard link, so deleting a folder does not break the current one.
# Asked only interactively: --yes does not delete downloads.
cleanup_old_models() {
  local QWEN4INS_dir="${QWEN4INS_VAL[DESTDIR]}/models" QWEN4INS_q QWEN4INS_f
  [[ $QWEN4INS_INTERACTIVE == yes ]] || return 0
  for QWEN4INS_q in $QWEN4INS_QUANTS; do
    [[ $QWEN4INS_q != "${QWEN4INS_VAL[QUANT]}" && -d $QWEN4INS_dir/$QWEN4INS_q ]] || continue
    if ask_yn "Delete the unused GGUF files of $QWEN4INS_q (frees $(gb "$(freed_bytes "$QWEN4INS_dir/$QWEN4INS_q")"))?" n; then
      rm -rf --one-file-system "${QWEN4INS_dir:?}/$QWEN4INS_q"
      info "Deleted the GGUF files of $QWEN4INS_q"
    fi
  done
  [[ ${QWEN4INS_VAL[VISION]} != yes ]] || return 0
  for QWEN4INS_f in "$QWEN4INS_dir/${QWEN4INS_MMPROJ%% *}" "$QWEN4INS_dir/${QWEN4INS_MMPROJ%% *}.part"; do
    [[ -f $QWEN4INS_f ]] || continue
    if ask_yn "Delete the unused vision projector $(basename "$QWEN4INS_f") ($(gb "$(stat -c %s "$QWEN4INS_f")"))?" n; then
      rm -f "$QWEN4INS_f"
      info "Deleted $(basename "$QWEN4INS_f")"
    fi
  done
}

finish() {
  local QWEN4INS_ip QWEN4INS_host
  QWEN4INS_ip=$(listen_addresses | sed -n '1p')
  [[ -n $QWEN4INS_ip ]] || QWEN4INS_ip=$(hostname -I 2>/dev/null | awk '{print $1}')
  [[ $QWEN4INS_ip != *:* ]] || QWEN4INS_ip="[$QWEN4INS_ip]"
  QWEN4INS_host="${QWEN4INS_ip:-<this host>}:${QWEN4INS_VAL[WEB_PORT]}"
  cat <<EOF

$QWEN4INS_MODEL_NAME (${QWEN4INS_VAL[QUANT]}) with llama.cpp $QWEN4INS_LLAMA_TAG is installed.
  Web chat      : http://$QWEN4INS_host/
  OpenAI API    : http://$QWEN4INS_host/v1     (/v1/chat/completions, /v1/responses, /v1/models)
  Anthropic API : http://$QWEN4INS_host        (/v1/messages)
  Model name    : $QWEN4INS_MODEL_ALIAS
  Context       : ${QWEN4INS_N_CTX:-unknown} tokens, shared by ${QWEN4INS_N_SLOTS:-?} slot(s)
  Services      : $QWEN4INS_UNIT, nginx.service (logs: journalctl -u ${QWEN4INS_UNIT%.service})
  Settings      : $QWEN4INS_CONF_FILE
  API key       : web page $(key_label "${QWEN4INS_VAL[WEB_API_KEY]}"), coding agents required
                  sudo sed -n 's/^LLAMA_API_KEY=//p' $QWEN4INS_ENV_FILE
                  (coding agents must be given this key)
EOF
  if [[ ${QWEN4INS_VAL[WEB_API_KEY]} == yes ]]; then
    echo "                  (the chat page asks for the key: \"Enter API Key\")"
  fi
  echo
  warn_small_context
}

# Warn when the context is small for coding agents.
warn_small_context() {
  [[ $QWEN4INS_N_CTX =~ ^[0-9]+$ ]] && ((QWEN4INS_N_CTX < QWEN4INS_SMALL_CTX)) || return 0
  warn "the context size ($QWEN4INS_N_CTX tokens) is smaller than $QWEN4INS_SMALL_CTX tokens, which is little for coding agents."
  if [[ ${QWEN4INS_VAL[CTX_SIZE]} == auto ]]; then
    warn "llama.cpp reduced the context to fit the memory; a smaller quantization, or more memory, gives a larger context."
  else
    warn "the context size was set with --ctx-size ${QWEN4INS_VAL[CTX_SIZE]}; re-run the installer with --ctx-size auto or a larger value for a larger context."
  fi
  echo >&2
}

do_install() {
  load_saved_config
  resolve_values
  prompt_values
  validate
  prompt_interfaces
  prompt_ufw
  show_summary
  preflight
  install_packages
  ensure_user
  prepare_destdir
  install_llama
  install_model
  write_key_files
  detect_nginx_group
  write_unit
  write_nginx
  [[ -n ${QWEN4INS_SAVED[DESTDIR]:-} && ${QWEN4INS_SAVED[DESTDIR]} != "${QWEN4INS_VAL[DESTDIR]}" ]] \
    && warn "the previous installation directory ${QWEN4INS_SAVED[DESTDIR]} is no longer used; remove it manually if not needed"
  start_services
  configure_ufw
  save_config
  smoke_test
  cleanup_old_models
  finish
}

# -------------------------------------------------------------- uninstall

do_uninstall() {
  local QWEN4INS_destdir QWEN4INS_user QWEN4INS_p QWEN4INS_rules QWEN4INS_x QWEN4INS_n=0
  load_saved_config
  QWEN4INS_destdir=${QWEN4INS_ARG[DESTDIR]:-${QWEN4_DESTDIR:-${QWEN4INS_SAVED[DESTDIR]:-${QWEN4INS_DEFAULT[DESTDIR]}}}}
  QWEN4INS_destdir=${QWEN4INS_destdir%/}
  QWEN4INS_user=${QWEN4INS_ARG[USER]:-${QWEN4_USER:-${QWEN4INS_SAVED[USER]:-${QWEN4INS_DEFAULT[USER]}}}}
  cat <<EOF
This will stop and remove the $QWEN4INS_MODEL_NAME service and delete:
  $QWEN4INS_UNIT_DIR/$QWEN4INS_UNIT
  $QWEN4INS_NGINX_SITE (and the link in sites-enabled)
  $QWEN4INS_CONF_DIR (including the API key)
  $QWEN4INS_destdir (llama.cpp and all downloaded GGUF files)
EOF
  confirm "Uninstall $QWEN4INS_MODEL_NAME?" || die "aborted (use --yes to uninstall non-interactively)"

  info "Stopping the service"
  if service_exists "$QWEN4INS_UNIT"; then
    systemctl disable --now "$QWEN4INS_UNIT" 2>/dev/null || true
    rm -f "${QWEN4INS_UNIT_DIR:?}/$QWEN4INS_UNIT"
  fi
  systemctl daemon-reload
  systemctl reset-failed "$QWEN4INS_UNIT" 2>/dev/null || true

  info "Removing nginx site"
  rm -f "$QWEN4INS_NGINX_LINK" "$QWEN4INS_NGINX_SITE"
  if command -v nginx >/dev/null && systemctl is-active --quiet nginx.service; then
    if nginx -t >/dev/null 2>&1; then
      systemctl reload nginx.service
    else
      warn "nginx configuration test failed; nginx was not reloaded"
    fi
  fi

  QWEN4INS_rules=${QWEN4INS_SAVED[UFW_RULES]:-}
  if [[ -n $QWEN4INS_rules ]] && command -v ufw >/dev/null; then
    for QWEN4INS_p in $QWEN4INS_rules; do
      # shellcheck disable=SC2046
      if ufw delete $(ufw_rule_args "$QWEN4INS_p") >/dev/null 2>&1; then
        info "Removed the ufw rule for $(ufw_rules_text "$QWEN4INS_p")"
      fi
    done
  fi

  if [[ -d $QWEN4INS_destdir ]]; then
    if [[ -e $QWEN4INS_destdir/$QWEN4INS_MARKER ]]; then
      info "Removing $QWEN4INS_destdir"
      rm -rf --one-file-system "${QWEN4INS_destdir:?}"
    else
      warn "$QWEN4INS_destdir does not look like a $QWEN4INS_APP_NAME installation; not removed"
    fi
  fi
  rm -rf "${QWEN4INS_CONF_DIR:?}" "/var/cache/$QWEN4INS_APP_NAME"

  cat <<EOF

$QWEN4INS_MODEL_NAME was uninstalled.
The apt packages (nginx-full, ...) and the service user $QWEN4INS_user were kept.
Remove them manually if they are no longer needed, e.g.:
  sudo userdel $QWEN4INS_user
EOF
  for QWEN4INS_x in $QWEN4INS_EXCLUSIVE_UNITS; do
    service_exists "$QWEN4INS_x" || continue
    if systemctl is-enabled --quiet "$QWEN4INS_x" 2>/dev/null; then continue; fi
    QWEN4INS_n=$((QWEN4INS_n + 1))
    cat <<EOF
$QWEN4INS_x is installed but not enabled (installing $QWEN4INS_APP_NAME stops and disables it).  To use it again:
  sudo systemctl enable --now ${QWEN4INS_x%.service}
EOF
  done
  ((QWEN4INS_n < 2)) || echo "Enable only one of them: they do not run at the same time."
}

main() {
  parse_args "$@"
  check_platform
  if [[ $QWEN4INS_ACTION == uninstall ]]; then
    do_uninstall
  else
    do_install
  fi
}

# Not run when the file is sourced (for tests).
if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
  main "$@"
fi
