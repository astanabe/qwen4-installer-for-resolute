# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Repository state

The repository contains `install-qwen4.sh` (the installer, a single bash file), `README.md` (the specification and user documentation), `LICENSE` (MIT) and this file.

The installer is written, its parts have been tested without root (see "Testing"), and **two fresh installations as root (`UD-Q4_K_XL`, `Q8_0`) and `--uninstall` succeeded on the development machine** (2026-12-05). Re-runs and the rest of the list under "Handover" have not been done on a real system. `README.md` is the source of truth for behaviour: a change to behaviour goes into the README and the script together.

## Commands

There is no build system and no test suite in the repository.

```
bash -n install-qwen4.sh
shellcheck install-qwen4.sh        # reports nothing; keep it that way
bash install-qwen4.sh --help       # works without root
```

Running the installer:

```
sudo bash install-qwen4.sh                    # interactive install
sudo bash install-qwen4.sh --destdir /opt/qwen4 --model 35b-a3b --quant UD-Q4_K_XL ...   # non-interactive
sudo bash install-qwen4.sh --uninstall
```

The installer runs as root and changes the host: it installs apt packages, creates a service user, writes a systemd unit, `/etc/qwen4` and ufw rules, downloads 20 to 110 GB of GGUF files, and stops and disables `deepseek-maya.service`, `glm-maya.service` and `qwen-strata.service`. `sudo` needs a password on the development machine, so the user runs it (`! sudo bash install-qwen4.sh`). Do not ask for that unless the task calls for a real installation.

## What the installer does

It sets up one systemd service, `qwen4.service`, running llama.cpp's `llama-server` (pinned release `b13002`, prebuilt binaries) with a Qwen4-35B-A3B GGUF quantization from `unsloth/Qwen4-35B-A3B-GGUF`. llama-server is the only component: it serves the chat page, the OpenAI-compatible API and the Anthropic-compatible API on TCP 8080. There is no nginx and no application code. Target platform is Ubuntu 26.04 on x86_64 only.

Order in `do_install` (it matters): settings (`load_saved_config`, `resolve_values`, `prompt_values`, `validate`, `prompt_interfaces`, `prompt_ufw`, `show_summary`) → `preflight` → apt → user, destdir → `install_llama`, `install_model` → `write_env_file`, `write_unit` → `start_services` (stop own unit, stop and disable the three other services, GPU probe, `start --no-block`) → `configure_ufw` → `save_config` (before the tests on purpose, so that a failed test leaves a re-runnable and uninstallable state) → `smoke_test` → `cleanup_old_models` → `finish`.

The unit's command line is assembled by `llama_host` and `llama_options`; the fixed data (release assets, the pinned Hugging Face revision, 23 quantizations, the four engram tables, the vision projector, all with SHA-256 and size) is at the top of the script.

## Sibling installers

This installer is one of a family kept in sibling directories (`../plamo-3-translate-installer-for-resolute`, `../qwen-strata-installer-for-resolute`, `../glm-maya-installer-for-resolute`, `../deepseek-maya-installer-for-resolute`). Keep the scripts recognisably parallel; read the sibling before designing something new.

- From `install-plamo-3-translate.sh` (closest relative): settings resolution, GPU selection by PCI address, the interface and ufw functions, `download_verified`, `install_llama`, the unit with the `/health` wait in `ExecStartPost=`, `probe_gpus` / `report_gpus`.
- From `install-qwen-strata.sh`: `ask_yn` / `ask_bool`, `unit_in_use` / `exclusive_units_in_use` / `disable_exclusive_units`, the WSL check, destdir as the home of the service user, `port_in_use_by_others` by cgroup, the hints at the end of `--uninstall`, the `main` guard for sourcing.
- Differences on purpose: `prompt_values` checks the backend and asks for the GPUs between the other questions (the order of the README), so `validate` does not check them; interfaces are IPv4 only and matter only when llama-server is exposed; sizes are printed in GB (10^9 bytes, `gb`) as in the README, except GPU memory (`human`); JSON is read with `grep`, not python (python3 is only needed for `vulkan_devices`); the API key is given to curl on standard input (`api_curl`).

The services share hosts, so ports and unit names are a cross-repository contract: plamo 18080/28080, qwen-strata 38080/38081, glm-maya 48080/48081, deepseek-maya 58080/58081, qwen4 8080. `qwen4.service` conflicts with the three heavy services and is ordered after `plamo-3-translate-llama.service`. The other installers do not stop and disable `qwen4.service` yet; that change belongs to their repositories.

## Design rules

Agreed with the user; do not change without asking. A change to any of these goes into the README and the script together.

- **Single file.** `install-qwen4.sh` must work when copied alone to a machine. It sources nothing (`install.conf` and `os-release` are parsed).
- **Every prompt has an option and an environment variable** (`--foo-bar` ↔ `QWEN4_FOO_BAR`). Only values not given are asked; when stdin is not a terminal, defaults are used. Some options are never asked (`--model`, `--kv`, `--mtp`, `--vision`).
- **Value precedence:** command-line option, environment variable, previous installation (`/etc/qwen4/install.conf`), default.
- **Re-running updates in place.** Downloads are reused after SHA-256 verification against checksums built into the script; a generated API key is kept. Deleting downloads is offered only interactively (`--yes` never deletes them).
- **Exposure and API key are one switch.** Exposed (the default): the selected interfaces, and a generated key in `/etc/qwen4/llama-server.env` is required. Not exposed (`--no-expose-llama`): `127.0.0.1` and the UNIX socket, no key; the key file is kept but the unit has no `EnvironmentFile=`.
- **Thinking mode only, at the model's default level.** The server defaults are the sampling values Qwen recommends for the thinking mode; the non-thinking values are not used. `--reasoning-effort` is not passed (decided 2026-12-05 after the trial: with a server-wide level, requests that send only `enable_thinking: false` fail with HTTP 500, and the chat page does that for "Off" and for titles). The default level is therefore the model's `high`.
- **`--ctx-size auto` means `--fit-ctx 262144`** without `-c` (decided 2026-12-05: `--fit` alone gives 4096 on every machine whose GPU cannot hold the whole model). An explicit size becomes `-c N`. The installer reports the size that results.
- **MTP and vision are off by default** (`--mtp`, `--vision`). `--no-prefill-assistant`, which the sibling plamo installer passes to llama-server, is deliberately not used here.
- **Uninstall is guarded** by the marker `<destdir>/.qwen4-installation` and keeps apt packages and the service user.

## Code conventions

- Every shell variable, global or `local`, is prefixed with `QWEN4INS_`. Exceptions: bash's own variables, the user-facing `QWEN4_*` environment variables, `DEBIAN_FRONTEND`, and the key names inside `install.conf` and the associative arrays.
- The API key never appears on a command line: llama-server gets it from `EnvironmentFile=`, curl from standard input (`curl --config -`).
- Yes/no questions ask again on invalid input (`ask_yn`); other invalid answers stop the installer in `validate`.
- `main` runs only when the file is executed, not when it is sourced.

## Facts that are easy to get wrong

All of these were observed with b13002 on 2026-12-05. Qwen4 and the llama.cpp options it needs are recent; check `llama-server --help` or `tools/server/README.md` at the pinned tag rather than relying on memory.

- Every quantization is split into GGUF files in its own directory on Hugging Face (`<quant>/Qwen4-35B-A3B-<quant>-0000N-of-0000M.gguf`): two files, three for `BF16`. llama-server is given the first one and finds the others next to it.
- The last file holds only the engram table (`per_layer_token_embd.weight`). It is byte-identical across the quantizations that share a table type (IQ4_NL for `UD-IQ1_S` to `UD-Q4_K_XL`, Q5_1 for the `UD-Q5` ones, Q8_0 for `UD-Q6_K`, `UD-Q6_K_XL`, `Q8_0` and `UD-Q8_K_XL`), which is why `install_model` hard-links it from another quantization's directory instead of downloading it again. The files under `engram/` in the repository have other checksums (other split numbers) and are not used.
- The engram is read from disk on demand with `--load-mode mmap --lazy-mode on`. **Do not add `-ot per_layer_token_embd=CPU`** (Unsloth's examples have it): any `-ot` makes `--fit` abort ("tensor_buft_overrides already set by user"), and llama-server then tries to put the whole model on the GPU.
- `--fit` reduces the context first, down to `--fit-ctx` (default 4096), and only then keeps layers in RAM. It looks at the free memory of the GPUs; with the cpu backend at the total RAM. The KV cache for 1048576 tokens is about 30 GB (f16).
- The chat template accepts the reasoning efforts `low`, `high`, `xhigh` and `off`/`none`; llama-server answers HTTP 400 for `minimal`, `medium`, `max`. Combining `enable_thinking: false` with an effort other than `off` raises a template exception (HTTP 500).
- The MTP head is inside every GGUF file; there is no draft model file.
- llama-server opens its TCP port and socket only after the model is loaded (in router mode, without a model, at once). During loading it reacts to SIGTERM only when the load has finished.
- The chat page is served gzip-compressed only: `curl` needs `--compressed` (otherwise HTTP 415).
- With an API key, `/` and `/health` stay open; `/v1/models`, `/props`, `/slots` need the key. The key works as `Authorization: Bearer` and as `x-api-key`.
- `--list-devices` of the `cuda13` build lists a GPU below compute capability 7.5, but loading a model aborts ("no kernel image is available"). Hence `detect_gpu` and the check in `preflight`.
- The `bNNNNN` releases of llama.cpp are all marked pre-release; "latest release" on GitHub is a different, versioned tag. CUDA backends need the separate `cudart-*` archive of the same release. The binaries have `RUNPATH=$ORIGIN`, so no `LD_LIBRARY_PATH` is needed.
- Bumping the llama.cpp version or the Hugging Face revision changes asset names, sizes and checksums in the script, and the "Engine" and "Quantization" sections of the README. The checksums come from the GitHub API (`digest` of the release assets) and the Hugging Face API (`/api/models/unsloth/Qwen4-35B-A3B-GGUF?blobs=true`, `lfs.sha256`); generate the tables from them, do not type them.

## Keeping the README consistent

- The quantization list appears in the `--quant` row of the options table, in the "Quantization" table, in the script (`QWEN4INS_QUANTS`, `QWEN4INS_QUANT`) and in `usage`. Keep them identical and in the same order. The sizes in the "Quantization" table are what `gb "$(quant_size ...)"` prints.
- The options tables of the README should match the script's `--help` output.
- The "Verification" section separates what has been checked from what has not. Move items across only when they have actually been tested, and say on what hardware.

## Testing

The test scripts are not in the repository; they are written in the session's scratch directory and not kept. Recreate them when the corresponding code changes. Everything below runs as a normal user.

- Source the script from a test shell whose `$0` is not the script (`bash -c '... source "$1" ...' name install-qwen4.sh`), set `QWEN4INS_INTERACTIVE`, and override functions after sourcing. The paths are `readonly`: to render files, source a copy made with `sed` that redirects `QWEN4INS_UNIT_DIR` and `QWEN4INS_CONF_DIR` (and `QWEN4INS_MMPROJ` for stand-in files) to a scratch directory.
- Settings: a fake `nvidia-smi` in `PATH` answering the `--query-gpu=` forms used (`driver_version`, `compute_cap`, `pci.bus_id`, `memory.total`, `memory.used`, `uuid`), overrides for `gpu_vendors`, `gpu_devices`, `net_interfaces`, `ufw_active`; then `parse_args` → `resolve_values` → `prompt_values` → `validate` → `prompt_interfaces` → `prompt_ufw`, with answers on standard input for the interactive cases (`read -p` prints no prompt then). Checked: precedence, defaults without a terminal, each rejected value, the backend suggestion, the GPU and interface questions.
- Unit: `write_unit` into the scratch directory for each option combination, compare `ExecStart=` literally, `systemd-analyze verify` (it only complains that the binary does not exist).
- Coexistence: override `service_exists` and `systemctl` (`is-enabled`, `show -p ActiveState`, `disable`); each of the three units in each state, all together, a failing `disable`, and the hint loop at the end of `do_uninstall` (extract it; do not run `do_uninstall`).
- Model files: replace entries of `QWEN4INS_QUANT` and `QWEN4INS_TABLE` with the checksums of small files and override `curl` to copy from a directory; check download, reuse, the hard link (`stat -c %h`), a corrupt file, `missing_download`, `cleanup_old_models`.
- ufw: override `ufw` (`status` output, log of the other calls).
- `wait_health`: override `curl`, `unit_prop`, `sleep`; keep the step counter in a file (`$(curl ...)` runs in a subshell) and wrap the run in `timeout`.
- Against a real llama-server: download a llama.cpp build and a quantization into a directory outside the repository (not `/tmp`, which is a tmpfs here), start `llama-server` by hand on `127.0.0.1` with a free port and the output of `llama_options`, then call `smoke_test` and `finish` with `unit_prop` overridden. Keep the PID of each server you start and stop exactly that PID (`pkill llama-server` would also hit the plamo service); wait for it to exit before starting the next one, or the GPU memory is still taken.
- The first 2026-12-05 session ran 191 such checks plus the real-server runs listed in the README's "Verification".

## Handover

State on 2026-12-05: script, README and this file are committed on `main`. The repository uses SHA-1 object names, like its siblings (it was first created with SHA-256, which one of the two remotes that `git push` goes to did not accept). Commit and push only when the user asks.

History on the development machine (2026-12-05): the user ran `sudo bash install-qwen4.sh` interactively at 12:05 (defaults, `cuda12`, GPU `0000:04:00.0`, interface `enp7s0`, exposed, ufw rule `8080@enp7s0`), after moving the two `UD-Q4_K_XL` files of the trial into `/opt/qwen4/models/UD-Q4_K_XL/`. It worked at the first attempt: unit active after 46 s, no restart, context 262144, 4 slots, 7109 MiB of the GPU, about 14 tokens/s. The user opened the chat page from another PC (it shows "Server Connection Error" / "Enter API Key" until the key is entered) and then ran `sudo bash install-qwen4.sh --uninstall` at 12:43, which removed everything it should. Then the user installed `Q8_0` (the installer downloaded 60 GB itself and reused the user `qwen4`): service started 13:05, active after 47 s, context 262144, 4 slots, about 12 tokens/s; uninstalled again at 13:16. The installer's terminal output was never seen; the state was read from `systemctl`, the journal, `/etc/qwen4/install.conf` and the open ports.

**qwen4 is not installed now.** The service user `qwen4` (home `/opt/qwen4`) is left, as designed. No GGUF files are left, so the next installation downloads them again (36.2 GB for the default, a few minutes on this line). What remains of the trial is in `~/.cache/qwen4-installer-trial/` (llama.cpp `cpu`, `cuda12`, `cuda13`, `mmproj-BF16.gguf`, the archives; about 4 GB) and can be deleted when no more trials are planned.

Without root one can read: `systemctl status qwen4`, `journalctl -u qwen4`, `/etc/qwen4/install.conf`, the unit file, `ss -ltn`, `nvidia-smi`, and `/health`, `/` (with `--compressed`) and the 401 of `/v1/models`. Not readable: the API key, `ufw status`.

The development machine: Ryzen 9 3950X, 121 GiB RAM, GTX 1070 8 GB (compute capability 6.1, so `cuda12`) plus a GT 710 that the NVIDIA driver does not handle (the installer lists it as a second NVIDIA GPU with unknown memory and asks which GPUs to use), ufw active, four network interfaces, plamo-3-translate installed (TCP 18080 and 28080; its llama unit was enabled but not running during the trial, so the GPU was free; when it runs it takes about 7 GB of the GPU and qwen4 will run almost entirely from RAM).

Still to do with the user (who runs the `sudo` commands), in this order; record the results in the README ("Verification", the "Status" note, "Known limitations"):

1. Done: two fresh installations (the second downloading the GGUF files itself and finding the user `qwen4`), the chat page from another PC, `--uninstall` twice (see above). Not exercised: `systemctl show -p Job` in `wait_health` (plamo was not loading), apt (unknown whether anything was missing), downloads of GGUF files by the installer itself; not looked at: `sudo ufw status` after the uninstall (the rule `8080@enp7s0` should be gone).
2. A re-run with the same settings on an existing installation (in place; the API key must not change).
3. A coding agent from another host, through both APIs; the chat page on a phone.
4. A re-run with another `--quant` of the same table type (the table file is linked, the old directory offered for deletion), `--no-expose-llama` and back (same key, ufw rule removed and added).
5. A reboot with plamo-3-translate enabled: `qwen4` starts only after `plamo-3-translate-llama.service` has loaded its model.

Not possible on the development machine: Vulkan, ROCm, `cuda13` on a supported GPU, several usable GPUs, the three other heavy services (not installed there), a machine with little RAM.

Open questions from the trial, not decided: whether the default context floor of 262144 is the right trade-off on small GPUs (measured on the GTX 1070: 23 tokens/s at 131072, 14 at 262144, 10 at 1048576); whether `--moe-cache-mib` helps when the model does not fit in the GPU memory.
