# qwen4-installer-for-resolute

Qwen4 installer script for Ubuntu 26.04 LTS Resolute Raccoon (Server or Desktop)

The installer sets up llama.cpp's `llama-server` and Qwen4-35B-A3B as a systemd service, for web browsers (PC and phone) and coding agents on an intranet. llama-server itself is the web server: it provides the chat page (Llama Chat), the OpenAI-compatible API and the Anthropic-compatible API on one port. There is no nginx in front of it.

> **Status**: the installer (`install-qwen4.sh`) has been run on one machine (NVIDIA GPU, `cuda12`): two fresh installations (`UD-Q4_K_XL` and `Q8_0`), the chat page from another PC, and `--uninstall` after each. Re-runs, the other backends and the coexistence with the other services have not been tried on a real system yet. See [Verification](#verification).

## Prerequisites

- Ubuntu 26.04 LTS (Resolute Raccoon), x86_64, Server or Desktop. Ubuntu on WSL is not supported (the installer detects it and stops).
  - On Desktop, the display also uses GPU memory, so the context size chosen automatically may be smaller; the service stops while the machine is suspended.
- Root privileges (`sudo`)
- Internet access to GitHub (llama.cpp), Hugging Face (models) and the Ubuntu apt repositories
- Enough disk space and memory for the selected quantization (see [Quantization](#quantization)); the installer checks them and warns if they look insufficient
- **GPU driver installed in advance** (only for GPU backends). The installer does not install GPU drivers; it installs only the user-space libraries of the selected backend.
  - NVIDIA (`cuda12`, `cuda13`): install the NVIDIA driver and reboot (e.g. `sudo ubuntu-drivers install`), so that `nvidia-smi` works. CUDA 12.8 needs driver 570 or later and CUDA 13.5 needs driver 580 or later. The installer stops if `nvidia-smi` does not work.
  - AMD / Intel (`vulkan`, `rocm`): the in-kernel `amdgpu` / `i915` / `xe` driver must be loaded (`/dev/dri` exists; ROCm also needs `/dev/kfd`).

## Usage

```
sudo bash install-qwen4.sh                                            # interactive install
sudo bash install-qwen4.sh \
    --destdir /opt/qwen4 --model 35b-a3b --quant UD-Q4_K_XL ...       # non-interactive install
sudo bash install-qwen4.sh --uninstall                                # uninstall
```

- Run as root. The installer is a single file and needs nothing else from this repository.
- Every prompt has a corresponding command-line option and environment variable. Only values that are not given are asked. When standard input is not a terminal, the defaults are used without prompting.
- Values are taken in this order: command-line option, environment variable, the previous installation (`/etc/qwen4/install.conf`), default.
- Re-running the installer updates the existing installation in place (the systemd unit and the other generated files are overwritten; already-downloaded GGUF files and the llama.cpp build are reused after checksum verification). If the quantization changed, the installer offers to delete the GGUF files that are no longer used. An API key generated for llama-server is kept.
- `--uninstall` stops and disables the service and removes the systemd unit, `/etc/qwen4`, `/var/cache/qwen4`, the ufw rules added by the installer and destdir (with llama.cpp and all downloaded files). apt packages and the service user are kept. Other services are not touched (see [Coexistence with other services](#coexistence-with-other-services)).

### Options

Asked interactively when not given:

| Option | Environment variable | Default |
|---|---|---|
| `--destdir DIR` | `QWEN4_DESTDIR` | `/opt/qwen4` |
| `--user NAME` | `QWEN4_USER` | `qwen4` |
| `--quant UD-IQ1_S\|UD-IQ1_M\|UD-IQ2_XXS\|UD-IQ2_XS\|UD-IQ2_S\|UD-IQ2_M\|UD-Q2_K_XL\|UD-IQ3_XXS\|UD-IQ3_S\|UD-Q3_K_XL\|UD-IQ4_XS\|UD-IQ4_NL\|UD-Q4_K_S\|UD-Q4_K_M\|UD-Q4_K_XL\|UD-Q5_K_S\|UD-Q5_K_M\|UD-Q5_K_XL\|UD-Q6_K\|UD-Q6_K_XL\|Q8_0\|UD-Q8_K_XL\|BF16` | `QWEN4_QUANT` | `UD-Q4_K_XL` |
| `--backend cpu\|vulkan\|cuda12\|cuda13\|rocm` | `QWEN4_BACKEND` | suggested from the detected GPU |
| `--gpus PCI[,PCI...]\|all` | `QWEN4_GPUS` | one GPU, chosen as described below (asked when the backend sees two or more GPUs) |
| `--ctx-size N\|auto` | `QWEN4_CTX_SIZE` | `auto` (the model maximum 1048576, reduced down to 262144 to fit the memory) |
| `--llama-port PORT` | `QWEN4_LLAMA_PORT` | `8080` |
| `--expose-llama` / `--no-expose-llama` | `QWEN4_EXPOSE_LLAMA` (`yes`/`no`) | `yes` |
| `--interfaces all\|IF[,IF...]` | `QWEN4_INTERFACES` | `all` (asked when llama-server is exposed and two or more interfaces have addresses) |
| `--open-ports` / `--no-open-ports` | `QWEN4_OPEN_PORTS` (`yes`/`no`) | ask when llama-server is exposed and ufw is active |

Never asked (option or environment variable only):

| Option | Environment variable | Default |
|---|---|---|
| `--model 35b-a3b` | `QWEN4_MODEL` | `35b-a3b` (the only model for now) |
| `--kv f32\|f16\|bf16\|q8_0\|q5_1\|q5_0\|q4_1\|q4_0\|iq4_nl` | `QWEN4_KV` | `f16` |
| `--mtp` / `--no-mtp` | `QWEN4_MTP` (`yes`/`no`) | `no` |
| `--vision` / `--no-vision` | `QWEN4_VISION` (`yes`/`no`) | `no` |

Actions:

| Option | |
|---|---|
| `--yes` | answer yes to warnings, opening ufw ports and uninstalling |
| `--uninstall` | uninstall |
| `--help` | show the help |

Backend suggestion: an NVIDIA GPU with a working driver (`nvidia-smi`) gives `cuda13` for driver 580 or later when every NVIDIA GPU that `nvidia-smi` lists has compute capability 7.5 or higher, and `cuda12` otherwise (CUDA 13 does not support older GPUs such as the GeForce GTX 10 series: llama-server stops there with "no kernel image is available for execution on the device"; the installer warns when `cuda13` is chosen for such a GPU); an AMD GPU gives `vulkan`; otherwise `cpu`. The installer installs only the user-space libraries of the backend (`libvulkan1 mesa-vulkan-drivers`, and `python3` to list the Vulkan devices, for Vulkan; `libhipblas3 librocblas5 libamdhip64-7` for ROCm; the CUDA runtime comes from llama.cpp's `cudart` archive).

GPU selection: when the selected backend can use two or more GPUs (NVIDIA for CUDA, AMD for ROCm, NVIDIA/AMD/Intel for Vulkan), the installer lists them with their PCI addresses, total memory and memory in use, and asks which to use (numbers such as `1` or `1,2`, or `all`). `--gpus` takes PCI addresses as shown by `lspci -D` (e.g. `0000:03:00.0`). The default is one GPU: NVIDIA before AMD before Intel (this matters only for Vulkan), then the most free memory, then the largest memory, then the lowest PCI address. So a GPU that another service already uses, or that drives the display, is avoided when a freer one exists. The chosen GPU is saved, so a re-run keeps it; on a re-run, the memory used by the installed llama-server itself is not counted as in use (NVIDIA only). With `all`, llama.cpp uses every GPU it supports and splits the model across them. The selection is applied with `CUDA_VISIBLE_DEVICES` (GPU UUIDs), `ROCR_VISIBLE_DEVICES` or `GGML_VK_VISIBLE_DEVICES` in the unit (not set when every GPU of the backend is selected), and the GPUs llama-server uses are shown after it starts. The model does not have to fit in the GPU memory: llama-server (`--fit`) puts as much of it on the selected GPUs as fits and keeps the rest in RAM.

Context size: see [Engine](#engine).

KV format: `--kv` selects the data type of the KV cache (llama-server `-ctk` and `-ctv`, the same type for both). `f16` is llama-server's default; the quantized types take less memory with some loss of accuracy.

MTP: `--mtp` turns on speculative decoding with the MTP head that every Qwen4 GGUF file contains (`--spec-type draft-mtp --spec-draft-n-max 2`); no extra file is downloaded. Unsloth measured about 1.2 to 1.4 times faster decoding with it. It is off by default.

Vision: `--vision` downloads the vision projector (`mmproj-BF16.gguf`, 0.9 GB) and passes it to llama-server (`--mmproj`), so that pictures can be attached in the chat page and sent through the APIs. Without it (the default) the model is text only.

Network interfaces: when llama-server is exposed and two or more network interfaces have global IPv4 addresses (container/VM bridges such as `docker0`, `virbr0` and `lxdbr0` are ignored), the installer asks on which of them llama-server accepts connections from other hosts (`all` or numbers). With selected interfaces, llama-server listens on their current IPv4 addresses plus `127.0.0.1`, and the ufw rules are limited to them (`ufw allow in on IF to any port PORT proto tcp`). The interface names are saved and the addresses are looked up at installation, so re-run the installer if an address changes. ufw rules added by an earlier run that are no longer wanted are removed.

API key: see [API key](#api-key).

### Files

```
<destdir>/                                  default /opt/qwen4; home directory of the service user
  .qwen4-installation                       marker checked by --uninstall
  llama.cpp/b13002-<backend>/               llama.cpp prebuilt binaries (with the CUDA runtime for cuda12 and cuda13)
  llama.cpp/current -> b13002-<backend>
  models/<quant>/Qwen4-35B-A3B-<quant>-0000N-of-0000M.gguf
                                            the GGUF files of the quantization (two; three for BF16)
  models/mmproj-BF16.gguf                   vision projector (only with --vision)
/etc/qwen4/
  install.conf                              settings of the installation
  llama-server.env                          API key (written when llama-server is exposed and kept afterwards;
                                            root and the service user only)
/etc/systemd/system/qwen4.service           llama-server (TCP port and socket /run/qwen4-llama/llama.sock)
/var/cache/qwen4/                           cache directory of llama-server (not used in normal operation)
```

Downloads are verified with SHA-256 checksums built into the installer (llama.cpp release assets and a pinned Hugging Face revision of the GGUF files).

## Models

- Qwen4-35B-A3B
  - https://huggingface.co/Qwen/Qwen4-35B-A3B
  - Quantized by Unsloth: https://huggingface.co/unsloth/Qwen4-35B-A3B-GGUF

Support for larger Qwen4 models is planned when Qwen releases them and llama.cpp support them.

## License

### License of this repository

The files in this repository (the installer and the documentation) are distributed under the MIT License. See [LICENSE](LICENSE).

### License of Qwen4-35B-A3B

The model files downloaded by the installer are not part of this repository. Qwen4-35B-A3B is distributed by Qwen under the Apache License 2.0, and so are the GGUF files of Unsloth.

- https://huggingface.co/unsloth/Qwen4-35B-A3B-GGUF/blob/main/LICENSE

The installer does not ask for an acceptance of the license. llama.cpp is distributed under the MIT License.

## Engine

- llama.cpp b13002
  - https://github.com/ggml-org/llama.cpp/releases/tag/b13002
  - Qwen4 (architecture `qwen4exp`) is supported from [ggml-org/llama.cpp#33626](https://github.com/ggml-org/llama.cpp/pull/33626) on, which b13002 contains.
- Prebuilt binary chosen by the user from:
  - CPU (`llama-b13002-bin-ubuntu-x64`)
  - Vulkan (`llama-b13002-bin-ubuntu-vulkan-x64`)
  - CUDA 12.8 / 13.5 (`llama-b13002-bin-ubuntu-cuda-*-x64`, with the CUDA runtime `cudart-llama-b13002-bin-ubuntu-cuda-*-x64`)
  - ROCm (`llama-b13002-bin-ubuntu-rocm-10.0-x64`)
- The installer detects available GPUs and suggests a default backend.
- llama-server options: `--jinja --alias qwen4`, the engram and sampling options below, the MTP and vision options when they are turned on, `-ctk` and `-ctv` when `--kv` is not `f16`, and `-c N` when a context size is given or `--fit-ctx 262144` when it is `auto`
- Context size: by default (`auto`) `-c` is omitted and `--fit-ctx 262144` is given. llama-server then starts from the model maximum (1048576 tokens), and its `--fit` feature reduces the context, down to 262144 tokens, when the model with the KV cache does not fit in the free memory of the selected GPUs (with the cpu backend: in the RAM); what still does not fit is kept in RAM. Without `--fit-ctx`, `--fit` reduces the context to 4096 tokens before it keeps anything in RAM, which is what every machine whose GPU cannot hold the whole model would get. The actual size is shown at the end of the installation. An explicit `--ctx-size N` (1024 to 1048576) is used as is, and `--fit` only decides how much of the model goes to the GPUs; the installer warns if the context is smaller than 131072 tokens. The KV cache takes about 30 GB for 1048576 tokens with `--kv f16` and comes out of the same GPU memory as the model, so on a small GPU a smaller context is faster (see [Verification](#verification)). llama-server's default number of parallel requests (4 slots) is kept; the slots share the context.
- Engram: Qwen4 has a large table of n-gram embeddings (`per_layer_token_embd.weight`, 11.5 GB for the default quantization), stored alone in the last GGUF file of each quantization. With `--load-mode mmap --lazy-mode on` llama-server reads the rows it needs from the disk on demand, so the table takes neither GPU memory nor, apart from the page cache, RAM. `-ot per_layer_token_embd=CPU`, which Unsloth's examples add, is deliberately not used: lazy mode keeps the table off the GPU by itself, and with any `-ot` option `--fit` gives up, after which llama-server tries to put the whole model on the GPU and fails when it does not fit. destdir should be on an SSD.
- MTP: `--spec-type draft-mtp --spec-draft-n-max 2` (only with `--mtp`)
- Vision: `--mmproj <destdir>/models/mmproj-BF16.gguf` (only with `--vision`)
- Sampling: the values Qwen recommends for the thinking mode are set as the defaults of the server, `--temp 1.0 --top-p 0.95 --top-k 20 --min-p 0.0`; for `UD-IQ1_S`, `UD-IQ1_M` and `UD-IQ2_XXS`, `--min-p 0.01 --presence-penalty 1.5` as recommended by Unsloth, because these quantizations sometimes loop. They apply to requests that do not set the values themselves. The values Qwen recommends for the non-thinking mode are not used anywhere: the installation is meant for the thinking mode only.
- Thinking: the reasoning effort is left to the default of the model, `high`. A client asks for another level per request (`reasoning_effort`: `xhigh`, `high`, `low`, or `off` for no thinking; in the chat page the reasoning level Extra High, High, Low or Off). llama-server rejects the other levels of the OpenAI API (`minimal`, `medium`, `max`) with HTTP 400, because the chat template of Qwen4 does not know them. `--reasoning-effort` of llama-server is deliberately not used to raise the default to `xhigh`: with a server-wide level, the chat template refuses every request that only says `enable_thinking: false` (HTTP 500, "Conflicting thinking settings"), and that is how the chat page turns thinking off and asks for chat titles. The thinking of earlier turns is preserved, as the model does by default. A request that turns thinking off is answered with the sampling values of the thinking mode unless it sets its own.
- The built-in tools and the MCP functions of llama-server (`--tools`, `--agent`, `--ui-mcp-proxy`, `--mcp-servers-config`) are not enabled.

## Quantization

Selected with `--quant`.

| `--quant` | Download | Weights without the engram | Engram table |
|---|---:|---:|---|
| `UD-IQ1_S` | 21.3 GB | 9.8 GB | IQ4_NL, 11.5 GB |
| `UD-IQ1_M` | 22.3 GB | 10.8 GB | IQ4_NL, 11.5 GB |
| `UD-IQ2_XXS` | 23.4 GB | 11.9 GB | IQ4_NL, 11.5 GB |
| `UD-IQ2_XS` | 24.5 GB | 13.0 GB | IQ4_NL, 11.5 GB |
| `UD-IQ2_S` | 25.5 GB | 14.0 GB | IQ4_NL, 11.5 GB |
| `UD-IQ2_M` | 26.6 GB | 15.1 GB | IQ4_NL, 11.5 GB |
| `UD-Q2_K_XL` | 27.7 GB | 16.2 GB | IQ4_NL, 11.5 GB |
| `UD-IQ3_XXS` | 28.7 GB | 17.2 GB | IQ4_NL, 11.5 GB |
| `UD-IQ3_S` | 29.8 GB | 18.3 GB | IQ4_NL, 11.5 GB |
| `UD-Q3_K_XL` | 30.9 GB | 19.4 GB | IQ4_NL, 11.5 GB |
| `UD-IQ4_XS` | 32.0 GB | 20.5 GB | IQ4_NL, 11.5 GB |
| `UD-IQ4_NL` | 33.1 GB | 21.6 GB | IQ4_NL, 11.5 GB |
| `UD-Q4_K_S` | 34.2 GB | 22.7 GB | IQ4_NL, 11.5 GB |
| `UD-Q4_K_M` | 35.2 GB | 23.7 GB | IQ4_NL, 11.5 GB |
| `UD-Q4_K_XL` (default) | 36.2 GB | 24.7 GB | IQ4_NL, 11.5 GB |
| `UD-Q5_K_S` | 41.3 GB | 25.9 GB | Q5_1, 15.4 GB |
| `UD-Q5_K_M` | 42.4 GB | 27.0 GB | Q5_1, 15.4 GB |
| `UD-Q5_K_XL` | 43.2 GB | 27.8 GB | Q5_1, 15.4 GB |
| `UD-Q6_K` | 50.9 GB | 29.2 GB | Q8_0, 21.8 GB |
| `UD-Q6_K_XL` | 52.2 GB | 30.5 GB | Q8_0, 21.8 GB |
| `Q8_0` | 60.0 GB | 38.2 GB | Q8_0, 21.8 GB |
| `UD-Q8_K_XL` | 62.3 GB | 40.5 GB | Q8_0, 21.8 GB |
| `BF16` | 112.8 GB | 71.9 GB | BF16, 41.0 GB |

- The figures are the file sizes in the Hugging Face repository (GB = 10^9 bytes). Download = weights + engram table; llama.cpp (up to 0.9 GB with the CUDA runtime) and, with `--vision`, the vision projector (0.9 GB) come on top.
- Weights without the engram: what llama-server keeps in RAM and GPU memory together, before the context. Unsloth gives as the memory needed (RAM + GPU memory, engram on the SSD): 10 to 11 GB for the 1-bit, 12 to 16 GB for the 2-bit, 17 to 19 GB for the 3-bit, 21 to 25 GB for the 4-bit, 26 to 28 GB for the 5-bit, 29 to 31 GB for the 6-bit and 41 GB for the 8-bit quantizations.
- The installer warns and asks whether to continue when the file system of destdir has less free space than the download size plus 3 GB (not counting files already downloaded), or when the available RAM plus the free memory of the selected GPUs is less than the weights without the engram plus 2 GB.
- The engram table file is the same file (same SHA-256) for all quantizations that share a table type. When the quantization is changed to one with the same table and the files of the old one are still there, the installer makes a hard link to the table file instead of downloading it again, and verifies it like any other file. Deleting the old quantization afterwards frees only its weights.

## Architecture

```
web browser / coding agent
  → llama-server (TCP 8080, on the selected network interfaces, or on 127.0.0.1 only if not exposed;
                  systemd unit qwen4.service, service user; GPU)
```

- llama-server provides the chat page Llama Chat (`/`), the OpenAI-compatible API (`/v1/chat/completions`, `/v1/completions`, `/v1/responses`, `/v1/models`) and the Anthropic-compatible API (`/v1/messages`, `/v1/messages/count_tokens`) on one port.
- By default llama-server is exposed to other hosts: the TCP port listens on `0.0.0.0` (or on the selected interfaces, see `--interfaces`) and an API key generated by the installer is required (see [API key](#api-key)). With `--no-expose-llama` it listens on TCP `127.0.0.1` only and no API key is set. In both cases it also listens on the UNIX socket `/run/qwen4-llama/llama.sock` (accessible only to the service user and root).
- The service runs as the user given at installation (default `qwen4`). If the user does not exist, it is created as a system user without login and with destdir as its home directory. An existing user is used only if its home directory is destdir. destdir and the files in it belong to root: llama-server only reads them.
- systemd unit: `Type=simple`, `Restart=on-failure`, `RestartSec=5`, `TimeoutStartSec=infinity`, supplementary groups `video` and `render`, `After=network-online.target plamo-3-translate-llama.service` and `Conflicts=deepseek-maya.service glm-maya.service qwen-strata.service` (see [Coexistence with other services](#coexistence-with-other-services)).
- `qwen4.service` counts as started only when the model is loaded, not when the llama-server process is running: an `ExecStartPost=` command in the unit waits until llama-server's `/health` returns HTTP 200 (asked through the UNIX socket), and systemd keeps the unit "activating" until then. `systemctl start` / `restart` return only then (use `--no-block` not to wait). If llama-server exits while it loads the model, the wait ends with a failure and systemd restarts the unit after 5 seconds.
- Logs: `journalctl -u qwen4`.
- TLS is out of scope.

### Coexistence with other services

The installer is meant to share one host with the services of four other installers. Their ports, service users and directories do not overlap, and this installer does not use nginx. Nothing below has an effect when the other service is not installed.

- **[deepseek-maya-installer-for-resolute](https://github.com/astanabe/deepseek-maya-installer-for-resolute)** (`deepseek-maya.service`, TCP 58080 and 58081), **[glm-maya-installer-for-resolute](https://github.com/astanabe/glm-maya-installer-for-resolute)** (`glm-maya.service`, TCP 48080 and 48081) and **[qwen-strata-installer-for-resolute](https://github.com/astanabe/qwen-strata-installer-for-resolute)** (`qwen-strata.service`, TCP 38080 and 38081): all four can be installed on one host, but only one of them runs at a time, because each of the other three needs a GPU and most of the RAM.
  - The unit declares `Conflicts=deepseek-maya.service glm-maya.service qwen-strata.service`. systemd applies `Conflicts=` in both directions, so starting one of the four stops the one that is running, although the units of the other three do not name `qwen4.service`.
  - If one of the three services is running or enabled, the installer stops and disables it before it starts `qwen4.service` (the summary shown before the installation says so). The service installed or re-installed last is therefore the one that runs and that starts at boot.
  - The installers of the other three do not know `qwen4.service` yet: they do not stop and disable it. Until they are updated, run `sudo systemctl disable --now qwen4` before installing or re-installing one of them.
  - Switch by hand with `sudo systemctl disable --now deepseek-maya glm-maya qwen-strata && sudo systemctl enable --now qwen4`, or likewise for one of the others. Keep only one of the four enabled: with more than one enabled, systemd starts only one of them at boot, and which one is not defined.
  - `--uninstall` does not enable the other services again; it prints the commands to do so.
  - While one of the three is running, its GPU counts as in use for the default GPU selection, so on a first installation give `--gpus` (or answer the question) if they are meant to use the same GPU.
- **[plamo-3-translate-installer-for-resolute](https://github.com/astanabe/plamo-3-translate-installer-for-resolute)** (`plamo-3-translate-llama.service`, `plamo-3-translate-uwsgi.service`, TCP 18080 and 28080): can run at the same time. Because llama-server sizes the context and the part of the model on the GPU from the memory that is free when it starts (`--fit`), the unit is ordered after `plamo-3-translate-llama.service`, which counts as started only when its model is loaded.
  - The same wait applies to `systemctl start qwen4` or `restart`, and to the start at the end of this installer, while `plamo-3-translate-llama.service` is still loading its model.
  - If the llama-server of plamo-3-translate exits while it loads its model, `qwen4` is started when that first attempt has failed; it does not wait for the retries.
  - Restarting the plamo services while `qwen4` runs leaves them only the memory `qwen4` left free; restart `qwen4` afterwards in that case.

### API key

- Exposed (the default): the installer generates an API key at the first installation, keeps it afterwards and passes it to llama-server through `/etc/qwen4/llama-server.env` (`LLAMA_API_KEY`). llama-server then requires the key for every request except `/health` and the files of the chat page, from other hosts and from the server itself alike.
  - Web browser: the chat page first shows "Server Connection Error" with an "Enter API Key" button; after the key is entered there, the chat works. The key is stored in the browser.
  - Coding agents: set it as the API key. llama-server accepts it as `Authorization: Bearer <key>` and as `x-api-key: <key>`, on both APIs.
- Not exposed (`--no-expose-llama`): llama-server listens on `127.0.0.1` and the UNIX socket only, and no API key is set.
- Switching between the two on a re-run keeps a key that was generated earlier, so that exposing llama-server again does not change the key: while llama-server is not exposed, the file stays but the unit does not read it.
- Show the key: `sudo sed -n 's/^LLAMA_API_KEY=//p' /etc/qwen4/llama-server.env`
- Anyone who holds the key can use the model and read the state of the server (`/slots`, `/props`). Changing the server's settings through the API is not enabled (`--props` is not given).

## Client

- Web browser (PC and phone): `http://<server>:8080/`
- Coding agent, OpenAI-compatible: base URL `http://<server>:8080/v1`
- Coding agent, Anthropic-compatible: base URL `http://<server>:8080`

The model name is `qwen4`. The API key is needed, also for requests from the server itself. With `--no-expose-llama` only clients on the server itself can connect, and any non-empty string works as the API key. Agents usually need to be told the context size, which the installer shows at the end. An agent that sends a reasoning effort must use `low`, `high` or `xhigh` (see [Engine](#engine)).

## Procedure

1. Ask the user for destdir (default `/opt/qwen4`), user name (default `qwen4`), quantization (default `UD-Q4_K_XL`), llama.cpp backend, GPUs to use (only if the backend sees two or more), context size (default `auto`: the model maximum, reduced down to 262144 to fit the memory), llama-server port (default 8080), whether to expose llama-server to other hosts (default yes), network interfaces to listen on (only if exposed and two or more have addresses) and whether to open the port in ufw (only if exposed, ufw is active and the port is not allowed yet); show a summary
2. Check prerequisites: Ubuntu 26.04 on x86_64 and not WSL, the port is not in use, destdir is empty or a previous installation, the service user's home directory, the GPU driver of the backend, free disk space and memory (warn and ask to continue if insufficient)
3. Install missing dependencies via apt: `curl ca-certificates iproute2`, the libraries llama.cpp's binaries need (`libgomp1 libssl3t64 libzstd1 zlib1g`) and the user-space libraries of the backend
4. Create the service user if needed and prepare destdir
5. Download llama.cpp (and the CUDA runtime), the GGUF files and the vision projector, verifying the checksums (the vision projector only with `--vision`); files already present and intact are reused, and an engram table that another downloaded quantization has is linked
6. Generate the API key, or reuse the existing one (only if exposed)
7. Stop and disable `deepseek-maya.service`, `glm-maya.service` and `qwen-strata.service` if they are running or enabled; write the systemd unit and `install.conf`; enable and start the service without waiting for the model
8. Configure ufw as answered in step 1 (if ufw became active after step 1, ask here)
9. Test: wait until llama-server has loaded the model (`/health`; up to 30 minutes; fails at once if llama-server exits or is restarted), show the GPUs in use and the actual context size, check that the chat page is served, that a request without the key is refused and one with the key is accepted (only if exposed), and that a short chat is answered through `/v1/chat/completions` and through `/v1/messages`
10. Offer to delete the GGUF files that are no longer used: other quantizations, and the vision projector without `--vision` (only when run interactively; `--yes` does not delete downloads)

## Known limitations

- Only fresh installations and `--uninstall` have been run as root, on one machine; re-runs have only been tested in parts, without root (see [Verification](#verification)).
- With the default context size, a machine whose GPUs cannot hold the whole model gets a context of 262144 tokens, and the KV cache for it takes GPU memory that the model could use. A smaller `--ctx-size` (for example 131072) is faster on small GPUs.
- A client that turns thinking off or sets its level must do so with `reasoning_effort` (`off`, `low`, `high`, `xhigh`) or with `enable_thinking`; the levels `minimal`, `medium` and `max` are rejected with HTTP 400.
- When llama-server is exposed (the default), the web chat page needs the API key too; there is no way to require the key from agents only or to do without a key.
- The automatic context size depends on the memory that is free when the service starts, so it can differ from one start to the next.
- llama-server listens on IPv4 addresses only.
- Video input needs `ffmpeg`, which the installer does not install.
- Does not run at the same time as the services of deepseek-maya-installer-for-resolute, glm-maya-installer-for-resolute and qwen-strata-installer-for-resolute; installing this one stops and disables the other three, but their installers do not stop this one yet.
- Intel GPUs are supported through Vulkan only. WSL is not supported.
- TLS is out of scope.

## Verification

Checked on 2026-12-05 on one machine (Ryzen 9 3950X, 121 GiB RAM, GeForce GTX 1070 8 GB with NVIDIA driver 580.196.07, a GeForce GT 710 that this driver does not handle, NVMe SSD, Ubuntu 26.04) with `UD-Q4_K_XL`. Except for the last item, llama-server b13002 was started by hand as a normal user with the options the installer writes into the unit.

- Downloads: the llama.cpp archives for `cpu`, `cuda12` and `cuda13`, the two GGUF files of `UD-Q4_K_XL` and the vision projector have the checksums built into the installer; the names, sizes and checksums of all 47 GGUF files of the 23 quantizations in the installer match the Hugging Face API at the pinned revision, and the sizes match the table under [Quantization](#quantization).
- Chat page and API key: the prebuilt binaries contain the chat page (served gzip-compressed only). With an API key, `/` and `/health` stay open and `/v1/models`, `/props` and `/slots` answer 401 without the key; the key is accepted as `Authorization: Bearer` and as `x-api-key`. `--host` takes `0.0.0.0` or several addresses together with the UNIX socket.
- APIs: `/v1/chat/completions` and `/v1/messages` answer; the thinking comes separately (`reasoning_content`, a `thinking` block). A short answer can consist of thinking only, which the installer's test accepts.
- Thinking: without `--reasoning-effort` the chat template gets `high`; `reasoning_effort` `xhigh`, `high`, `low` and `off` in a request work, `minimal` and `medium` give HTTP 400. With `--reasoning-effort xhigh`, a request with `enable_thinking: false` gave HTTP 500, which is why the option is not used.
- Engram: with `--lazy-mode on` the log says "lazy read enabled" for `per_layer_token_embd.weight` and the file-backed memory of the process stays at the size of the weights (24 GB). With `-ot per_layer_token_embd=CPU` in addition, the CUDA build logged "failed to fit params ... tensor_buft_overrides already set by user" and failed to allocate 22.7 GiB on the 8 GB GPU.
- Context and speed (decode speed of a short text, 4 slots in all cases):

  | Backend, context option | Context | GPU memory used | Speed |
  |---|---:|---:|---:|
  | `cuda12`, none (`--fit` alone) | 4096 | 7081 MiB | 24 tokens/s |
  | `cuda12`, `--fit-ctx 131072` | 131072 | 7091 MiB | 23 tokens/s |
  | `cuda12`, `--fit-ctx 262144` (the installer's `auto`) | 262144 | 7095 MiB | 14 tokens/s |
  | `cuda12`, `--fit-ctx 1048576` | 1048576 | 7845 MiB | 10 tokens/s |
  | `cpu`, `--fit-ctx 262144` (the installer's `auto`) | 1048576 | none | 11 tokens/s |

  With the full context, llama-server used 34 GB of RAM besides the weights (cpu backend). Loading took 8 to 45 seconds with the files in the page cache.
- MTP: llama-server starts with `--spec-type draft-mtp --spec-draft-n-max 2`; on the CPU a simple text was decoded at 15.8 instead of 10.6 tokens/s.
- Vision: with `--mmproj`, a question about a picture sent through `/v1/chat/completions` was answered correctly.
- `cuda13` on the GTX 1070 (compute capability 6.1): `--list-devices` shows the GPU, but loading the model ends with "CUDA error: no kernel image is available for execution on the device". `cuda12` works.
- GPU probe: with `-lv 4` the CUDA build logs `using device CUDA0 (NVIDIA GeForce GTX 1070) (0000:04:00.0) - 8020 MiB free` before `load_tensors:`, the form the installer parses.
- The installer's own logic, by sourcing the script as a normal user with stand-ins for `nvidia-smi`, `systemctl`, `ufw` and `curl`: value precedence, defaults without a terminal, the prompts, rejected values, the backend suggestion, the generated unit for the option combinations (`systemd-analyze verify`), the API key file, stopping and disabling the three other services, the ufw rules, download, reuse, linking of the engram table and the clean-up with small stand-in files, the wait for `/health`. The checks before the installation (`preflight`) were run on the machine itself, and the final tests and report against the llama-server started by hand, with and without an API key.
- A first installation as root, interactively (`sudo bash install-qwen4.sh`; `UD-Q4_K_XL`, `cuda12`, one of four network interfaces selected, exposed), with the two GGUF files put into destdir beforehand: they were verified and reused, and belong to root afterwards. The service user and the unit were created; the GPU probe ran as a transient unit and stopped; `qwen4.service` started once, without a restart, under its sandboxing (`ProtectSystem=strict`, `ProtectHome=read-only`) and became active after 46 seconds, when the model was loaded; llama-server listens on `127.0.0.1` and on the address of the selected interface, with a context of 262144 tokens in 4 slots and 7109 MiB of the GPU in use; the requests of the installer's tests (one refused without the key, a chat through each API at about 14 tokens/s) are in the journal; afterwards `/health` and the chat page answer 200 and `/v1/models` 401 without the key; the ufw rule for the selected interface is recorded in `install.conf`.
- A web browser on another PC of the intranet: the chat page opens with "Server Connection Error" and "Enter API Key", and works after the key is entered.
- `--uninstall` after that installation: the service stopped within a second; the unit, `/etc/qwen4`, `/var/cache/qwen4`, `/run/qwen4-llama` and destdir are gone, nothing listens on the port, the GPU memory is free, and the service user is kept. (Whether the ufw rule was removed was not looked at.)
- A second installation with `Q8_0` (weights 38.2 GB on the 8 GB GPU), in which the installer downloaded the GGUF files itself and used the service user left by the uninstall: the service became active 47 seconds after its start, with a context of 262144 tokens in 4 slots, and answered at about 12 tokens/s (`UD-Q4_K_XL`: 14); `--uninstall` again left nothing but the service user.

Not checked yet:

- A re-run (same key), a re-run with another quantization (table file linked), switching to `--no-expose-llama` and back (same key, ufw rule removed and added again), and an installation on a machine where apt packages are missing
- A web browser on a phone, and a coding agent on another host
- Vulkan, ROCm, `cuda13` on a GPU it supports, and more than one usable GPU
- Starting one of `deepseek-maya`, `glm-maya` and `qwen-strata` stops `qwen4` and the other way round; after a reboot `qwen4` starts only when the llama-server of plamo-3-translate has loaded its model
- That `--fit` reduces the context on a machine with little RAM and the cpu backend (seen only: it compares the need with the total RAM there)
- Memory use and speed when a context of 1048576 tokens is actually filled
- Whether `--moe-cache-mib` (a GPU cache for the experts kept in RAM) is worth setting when the model does not fit in the GPU memory
