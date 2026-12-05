# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Repository state

The repository contains `install-qwen4.sh` (the installer, a single bash file), `README.md` (the specification and user documentation), `LICENSE` (MIT) and this file.

The installer is written and its parts have been tested without root (see "Testing"). **In its present form (llama.cpp b13007, nginx in front of llama-server; changed on 2026-12-05) it was installed once and uninstalled once as root on the development machine** (2026-12-05 23:13 to 2026-12-06 00:00), with the chat page used from another PC. The earlier form (b13002, llama-server on the TCP port itself, no nginx) was installed twice (`UD-Q4_K_XL`, `Q8_0`) and uninstalled twice there the same day. Re-runs on a working installation and the rest of the list under "Handover" have not been done on a real system. `README.md` is the source of truth for behaviour: a change to behaviour goes into the README and the script together.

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

The installer runs as root and changes the host: it installs apt packages (among them `nginx-full`), creates a service user, writes a systemd unit, an nginx site, `/etc/qwen4` and ufw rules, reloads the system nginx, downloads 20 to 110 GB of GGUF files, and stops and disables `deepseek-maya.service`, `glm-maya.service` and `qwen-strata.service`. `sudo` needs a password on the development machine, so the user runs it (`! sudo bash install-qwen4.sh`). Do not ask for that unless the task calls for a real installation.

## What the installer does

It sets up one systemd service, `qwen4.service`, running llama.cpp's `llama-server` (pinned release `b13007`, prebuilt binaries) with a Qwen4-35B-A3B GGUF quantization from `unsloth/Qwen4-35B-A3B-GGUF`, and an nginx site `qwen4` in front of it (TCP 8080 by default). llama-server provides the chat page, the OpenAI-compatible API and the Anthropic-compatible API; it listens on the UNIX socket `/run/qwen4-llama/llama.sock` only and has no TCP port. There is no application code. Target platform is Ubuntu 26.04 on x86_64 only.

Order in `do_install` (it matters): settings (`load_saved_config`, `resolve_values`, `prompt_values`, `validate`, `prompt_interfaces`, `prompt_ufw`, `show_summary`) → `preflight` → apt → user, destdir → `install_llama`, `install_model` → `write_key_files`, `detect_nginx_group` (after apt: it asks nginx), `write_unit`, `write_nginx` → `start_services` (stop own unit, stop and disable the three other services, GPU probe, `start --no-block`, reload nginx) → `configure_ufw` → `save_config` (before the tests on purpose, so that a failed test leaves a re-runnable and uninstallable state) → `smoke_test` → `cleanup_old_models` → `finish`.

The unit's command line is assembled in `write_unit` (`--host` is the socket) and by `llama_options`; the nginx site is printed by `nginx_site`; the fixed data (release assets, the pinned Hugging Face revision, 23 quantizations, the four engram tables, the vision projector, all with SHA-256 and size) is at the top of the script.

## Sibling installers

This installer is one of a family kept in sibling directories (`../plamo-3-translate-installer-for-resolute`, `../qwen-strata-installer-for-resolute`, `../glm-maya-installer-for-resolute`, `../deepseek-maya-installer-for-resolute`). Keep the scripts recognisably parallel; read the sibling before designing something new.

- From `install-plamo-3-translate.sh` (closest relative): settings resolution, GPU selection by PCI address, the interface and ufw functions, the port functions (`port_number`, `port_problem`, `prompt_port`, `port_holder`, `web_port_in_use`), `download_verified`, `install_llama`, the unit with the `/health` wait in `ExecStartPost=`, `probe_gpus` / `report_gpus`, `detect_nginx_group`, `write_nginx` (restores the previous site when `nginx -t` fails) and the careful enabling, starting and reloading of nginx in `start_services`.
- From `install-qwen-strata.sh`: `ask_yn` / `ask_bool`, `unit_in_use` / `exclusive_units_in_use` / `disable_exclusive_units`, the WSL check, destdir as the home of the service user, `port_in_use_by_others` by cgroup, the hints at the end of `--uninstall`, the `main` guard for sourcing, and the API key arrangement: the engine always has the key, `nginx-key.conf` defines a variable with it, nginx adds it for the web page unless `--web-api-key` (`write_key_files`, `key_label`, the shape of `smoke_test` and `finish`).
- Differences on purpose: `prompt_values` checks the backend and asks for the GPUs between the other questions (the order of the README), so `validate` does not check them; there is one port only, because llama-server has no TCP port (plamo and qwen-strata keep their engine on 127.0.0.1); there is no `--agent-api-key` option, because agents always need the key; nginx decides by request headers on every path whether to add the key, where qwen-strata decides by path, because the chat page of llama-server uses the same paths as agents (`props`, `v1/models`, `v1/chat/completions`, `slots`, ...); sizes are printed in GB (10^9 bytes, `gb`) as in the README, except GPU memory (`human`); JSON is read with `grep`, not python (python3 is only needed for `vulkan_devices`); the API key is given to curl on standard input (`api_curl`).

The services share hosts, so ports and unit names are a cross-repository contract. Default ports as of 2026-12-05 (read from the scripts): plamo 8080/8081, qwen-strata 8080/8081, glm-maya 48080/48081, deepseek-maya 58080/58081, qwen4 8080. TCP 8080 is shared on purpose: each installer finds a port in use and asks for another one. `qwen4.service` conflicts with the three heavy services and is ordered after `plamo-3-translate-llama.service`. The installer of qwen-strata stops and disables `qwen4.service`; those of glm-maya and deepseek-maya do not yet, and that change belongs to their repositories. The READMEs of the siblings still describe this installer as it was (llama-server on TCP 8080, `--llama-port`).

## Design rules

Agreed with the user; do not change without asking. A change to any of these goes into the README and the script together.

- **Single file.** `install-qwen4.sh` must work when copied alone to a machine. It sources nothing (`install.conf` and `os-release` are parsed).
- **Every prompt has an option and an environment variable** (`--foo-bar` ↔ `QWEN4_FOO_BAR`). Only values not given are asked; when stdin is not a terminal, defaults are used. Some options are never asked (`--model`, `--kv`, `--mtp`, `--vision`).
- **Value precedence:** command-line option, environment variable, previous installation (`/etc/qwen4/install.conf`), default.
- **Re-running updates in place.** Downloads are reused after SHA-256 verification against checksums built into the script; a generated API key is kept. Deleting downloads is offered only interactively (`--yes` never deletes them).
- **llama-server is never exposed** (decided by the user on 2026-12-05). It listens on the UNIX socket only; nginx (`nginx-full`, the system nginx shared with other sites, default TCP 8080) is the only part other hosts reach, on the selected interfaces. There is no `--llama-port` and no `--expose-llama` any more.
- **API key: always required from coding agents, not from the web chat page by default** (decided by the user on 2026-12-05, to resemble qwen-strata for clients). llama-server always has the generated key (`/etc/qwen4/llama-server.env`, `EnvironmentFile=`). nginx adds it to the requests of the chat page, recognised by `Sec-Fetch-Site: same-origin`, an `Origin` equal to the `Host`, or (without `Origin`) a `Referer` on the `Host`; `--web-api-key` turns that off, so that the page asks for the key. There is no option to exempt agents (my reading of "APIキー必須"; qwen-strata has `--no-agent-api-key`).
- **Thinking mode only, at the model's default level.** The server defaults are the sampling values Qwen recommends for the thinking mode; the non-thinking values are not used. `--reasoning-effort` is not passed (decided 2026-12-05 after the trial: with a server-wide level, requests that send only `enable_thinking: false` fail with HTTP 500, and the chat page does that for "Off" and for titles). The default level is therefore the model's `high`.
- **`--ctx-size auto` means `--fit-ctx 262144`** without `-c` (decided 2026-12-05: `--fit` alone gives 4096 on every machine whose GPU cannot hold the whole model). An explicit size becomes `-c N`. The installer reports the size that results.
- **MTP and vision are off by default** (`--mtp`, `--vision`). `--no-prefill-assistant`, which the sibling plamo installer passes to llama-server, is deliberately not used here.
- **Uninstall is guarded** by the marker `<destdir>/.qwen4-installation` and keeps apt packages and the service user.

## Code conventions

- Every shell variable, global or `local`, is prefixed with `QWEN4INS_`. Exceptions: bash's own variables, the user-facing `QWEN4_*` environment variables, `DEBIAN_FRONTEND`, and the key names inside `install.conf` and the associative arrays.
- The API key never appears on a command line: llama-server gets it from `EnvironmentFile=`, curl from standard input (`curl --config -`), nginx from `/etc/qwen4/nginx-key.conf` (mode 0600, included by the site).
- Yes/no questions ask again on invalid input (`ask_yn`); other invalid answers stop the installer in `validate`.
- `main` runs only when the file is executed, not when it is sourced.

## Facts that are easy to get wrong

All of these were observed with b13002 on 2026-12-05 unless b13007 is named; `llama-server --help` of b13007 is identical to that of b13002. Qwen4 and the llama.cpp options it needs are recent; check `llama-server --help` or `tools/server/README.md` at the pinned tag rather than relying on memory.

- Every quantization is split into GGUF files in its own directory on Hugging Face (`<quant>/Qwen4-35B-A3B-<quant>-0000N-of-0000M.gguf`): two files, three for `BF16`. llama-server is given the first one and finds the others next to it.
- The last file holds only the engram table (`per_layer_token_embd.weight`). It is byte-identical across the quantizations that share a table type (IQ4_NL for `UD-IQ1_S` to `UD-Q4_K_XL`, Q5_1 for the `UD-Q5` ones, Q8_0 for `UD-Q6_K`, `UD-Q6_K_XL`, `Q8_0` and `UD-Q8_K_XL`), which is why `install_model` hard-links it from another quantization's directory instead of downloading it again. The files under `engram/` in the repository have other checksums (other split numbers) and are not used.
- The engram is read from disk on demand with `--load-mode mmap --lazy-mode on`. **Do not add `-ot per_layer_token_embd=CPU`** (Unsloth's examples have it): any `-ot` makes `--fit` abort ("tensor_buft_overrides already set by user"), and llama-server then tries to put the whole model on the GPU.
- `--fit` reduces the context first, down to `--fit-ctx` (default 4096), and only then keeps layers in RAM. It looks at the free memory of the GPUs; with the cpu backend at the total RAM. The KV cache for 1048576 tokens is about 30 GB (f16).
- The chat template accepts the reasoning efforts `low`, `high`, `xhigh` and `off`/`none`; llama-server answers HTTP 400 for `minimal`, `medium`, `max`. Combining `enable_thinking: false` with an effort other than `off` raises a template exception (HTTP 500).
- The MTP head is inside every GGUF file; there is no draft model file.
- llama-server opens its socket only after the model is loaded (in router mode, without a model, at once). During loading it reacts to SIGTERM only when the load has finished. It leaves the socket file behind when it exits (hence `ExecStartPre=rm -f`).
- llama-server creates its socket with the umask of the process and does not change it afterwards (b13007): with `UMask=0007` it is `srwxrwx---`, in the primary group of the service. The unit hands it to the group of the nginx workers with a last `ExecStartPost=/usr/bin/chgrp`, run as the service user, which works because that group is in `SupplementaryGroups=` (plamo's uWSGI does the same with `chown-socket`).
- **systemd sets owner, group and mode of a `RuntimeDirectory=` again before every command of the unit** (and chowns its contents when the directory had another owner or group). A first design made the directory setgid for the group of nginx with `ExecStartPre=+install -d -g GROUP -m 2750`; on the real system the directory was back at `drwxr-x--- qwen4 qwen4` when llama-server started, nginx got `Permission denied`, and the installation of 2026-12-05 23:03 stopped with "test failed: /health: HTTP 502". A test with `systemd-run --user` had passed because it used a directory that was not a `RuntimeDirectory=`: test unit features together, not one by one. In the user's own systemd, sandboxing options (`ProtectSystem=`, `PrivateTmp=`, ...) put the service into a user namespace, where `chgrp` to another group fails with EINVAL; leave them out of such a test.
- The chat page is served gzip-compressed only: `curl` needs `--compressed` (otherwise HTTP 415). This goes for every file of the page: Firefox asks for fonts without accepting gzip, gets 415 for `LlamaSans.*.woff2` and shows the page in another font (seen in the nginx access log on 2026-12-05; the same would happen without nginx). nginx could repair it (`gunzip on;` with `Accept-Encoding: gzip` towards llama-server, for the files of the page only; `nginx-full` has the gunzip module); not done, not decided.
- With an API key, `/`, the files of the chat page, `/health` and `/v1/health` stay open; everything else, also `/v1/models`, `/props` and `/slots`, needs the key (`tools/server/server-http.cpp`). The key is taken from `Authorization` (with or without `Bearer `), and from `x-api-key` only when there is no `Authorization` header; so nginx only has to set `Authorization` for the chat page. `--api-key` accepts several keys.
- The chat page (b13007) asks the server with relative paths: `./props`, `/v1/models`, `./v1/chat/completions`, `./v1/chat/completions/control`, `./slots`, `./v1/stream`, `./v1/streams/lookup`, and more that are not enabled here. It sets no referrer policy. The release has the page as a separate asset (`llama-<tag>-ui.tar.gz`), handy for reading it.
- Browsers send `Sec-Fetch-*` only to HTTPS and localhost, and no `Origin` with a same-origin GET: on an intranet over plain HTTP, a GET of the chat page can be recognised by its `Referer` only. This is from the specifications, not from a test with a browser.
- llama-server reflects any `Origin` in its CORS headers by default. A page of another site therefore could read answers, which is why nginx must not add the key for it.
- nginx: `proxy_set_header` directives are inherited only as a whole (all of them are at server level here); a `map` regex can use a back reference (`\1`) to compare two headers; an empty value for `proxy_set_header` means the header is not sent; the key file must exist before `nginx -t`.
- `--list-devices` of the `cuda13` build lists a GPU below compute capability 7.5, but loading a model aborts ("no kernel image is available"). Hence `detect_gpu` and the check in `preflight`.
- The `bNNNNN` releases of llama.cpp are all marked pre-release; "latest release" on GitHub is a different, versioned tag. CUDA backends need the separate `cudart-*` archive of the same release. The binaries have `RUNPATH=$ORIGIN`, so no `LD_LIBRARY_PATH` is needed.
- Bumping the llama.cpp version or the Hugging Face revision changes asset names, sizes and checksums in the script, and the "Engine" and "Quantization" sections of the README. The checksums come from the GitHub API (`digest` of the release assets) and the Hugging Face API (`/api/models/unsloth/Qwen4-35B-A3B-GGUF?blobs=true`, `lfs.sha256`); generate the tables from them, do not type them.

## Keeping the README consistent

- The quantization list appears in the `--quant` row of the options table, in the "Quantization" table, in the script (`QWEN4INS_QUANTS`, `QWEN4INS_QUANT`) and in `usage`. Keep them identical and in the same order. The sizes in the "Quantization" table are what `gb "$(quant_size ...)"` prints.
- The options tables of the README should match the script's `--help` output.
- The "Verification" section separates what has been checked from what has not. Move items across only when they have actually been tested, and say on what hardware.

## Testing

The test scripts are not in the repository; they are written in the session's scratch directory and not kept. Recreate them when the corresponding code changes. Everything below runs as a normal user.

- Source the script from a test shell whose `$0` is not the script (`bash -c '... source "$1" ...' name install-qwen4.sh`), set `QWEN4INS_INTERACTIVE`, and override functions after sourcing. The paths are `readonly`: to render files, source a copy made with `sed` that redirects `QWEN4INS_UNIT_DIR`, `QWEN4INS_CONF_DIR`, `QWEN4INS_RUN_DIR`, `QWEN4INS_NGINX_SITE` and `QWEN4INS_NGINX_LINK` (and `QWEN4INS_MMPROJ` for stand-in files, `QWEN4INS_HEALTH_TIMEOUT` for the time limit) to a scratch directory. Override `chown` when files are written (`write_key_files`).
- Settings: a fake `nvidia-smi` in `PATH` answering the `--query-gpu=` forms used (`driver_version`, `compute_cap`, `pci.bus_id`, `memory.total`, `memory.used`, `uuid`), overrides for `gpu_vendors`, `gpu_devices`, `net_interfaces`, `ufw_active`; then `parse_args` → `resolve_values` → `prompt_values` → `validate` → `prompt_interfaces` → `prompt_ufw`, with answers on standard input for the interactive cases (`read -p` prints no prompt then). Checked: precedence, defaults without a terminal, each rejected value, the backend suggestion, the GPU and interface questions. For the port question, override `ss` so that it prints a listener line with `users:(("nginx",pid=N,fd=5))` for the ports that are to be in use; "held by our own nginx" needs the saved `WEB_PORT`, the link of the site and the PID of the real `nginx.service` (its cgroup is read).
- Unit: `write_unit` into the scratch directory for each option combination, compare `ExecStart=` literally, `systemd-analyze verify` (it only complains that the binary does not exist).
- Coexistence: override `service_exists` and `systemctl` (`is-enabled`, `show -p ActiveState`, `disable`); each of the three units in each state, all together, a failing `disable`, and the hint loop at the end of `do_uninstall` (extract it; do not run `do_uninstall`).
- Model files: replace entries of `QWEN4INS_QUANT` and `QWEN4INS_TABLE` with the checksums of small files and override `curl` to copy from a directory; check download, reuse, the hard link (`stat -c %h`), a corrupt file, `missing_download`, `cleanup_old_models`.
- ufw: override `ufw` (`status` output, log of the other calls).
- nginx, without the real one: override `nginx` (`-t` with a sequence of exit codes, `-T` printing a `user` line) and `systemctl`; check `write_nginx` (accepted; rejected with and without a previous site; nginx broken anyway), `detect_nginx_group`, the nginx part of `start_services`, and the nginx block of `do_uninstall` (extract it with `sed`).
- nginx, the real one, as a normal user: `nginx -p DIR -c DIR/nginx.conf` with a configuration of your own (`pid`, `error_log`, `events {}`, `http { access_log; the five `*_temp_path`; include <the output of nginx_site>; }`) and a free high port given with `--web-port`; stop it with `-s stop`. Behind it either a small Python server on the UNIX socket that returns the request headers as JSON (which requests get the key), or the real llama-server.
- `wait_health`: override `curl`, `unit_prop`, `sleep`; keep the step counter in a file (`$(curl ...)` runs in a subshell) and wrap the run in `timeout`.
- Against a real llama-server: download a llama.cpp build and a quantization into a directory outside the repository (not `/tmp`, which is a tmpfs here; the socket and the nginx files may be in the scratch directory), start `llama-server` by hand with `umask 0007`, `LLAMA_API_KEY` in the environment, `--host <the socket>` and the output of `llama_options`, put the real nginx in front of it (see above), then call `smoke_test` and `finish` with `unit_prop` overridden. Keep the PID of each server you start and stop exactly that PID (`pkill llama-server` would also hit the plamo service); wait for it to exit before starting the next one, or the GPU memory is still taken.
- The first 2026-12-05 session ran 191 such checks plus the real-server runs with b13002; the second one (nginx, b13007) ran 74 checks for the changed parts and the runs with a real llama-server b13007 behind a real nginx listed in the README's "Verification". The unchanged parts (backend, GPUs, model files, coexistence) were not repeated.

## Handover

State on 2026-12-06: script, README and this file are committed on `main` and pushed (the change to nginx and llama.cpp b13007 is the second commit). The repository uses SHA-1 object names, like its siblings (it was first created with SHA-256, which one of the two remotes that `git push` goes to did not accept). Commit and push only when the user asks.

History on the development machine (2026-12-05), all with the earlier form (b13002, llama-server on TCP 8080 itself): the user ran `sudo bash install-qwen4.sh` interactively at 12:05 (defaults, `cuda12`, GPU `0000:04:00.0`, interface `enp7s0`, exposed, ufw rule `8080@enp7s0`), after moving the two `UD-Q4_K_XL` files of the trial into `/opt/qwen4/models/UD-Q4_K_XL/`. It worked at the first attempt: unit active after 46 s, no restart, context 262144, 4 slots, 7109 MiB of the GPU, about 14 tokens/s. The user opened the chat page from another PC (it shows "Server Connection Error" / "Enter API Key" until the key is entered) and then ran `sudo bash install-qwen4.sh --uninstall` at 12:43, which removed everything it should. Then the user installed `Q8_0` (the installer downloaded 60 GB itself and reused the user `qwen4`): service started 13:05, active after 47 s, context 262144, 4 slots, about 12 tokens/s; uninstalled again at 13:16. The installer's terminal output was never seen; the state was read from `systemctl`, the journal, `/etc/qwen4/install.conf` and the open ports.

History with the present form: a first run as root on 2026-12-05 at 23:03 (interactive, `cuda12`, GPU `0000:04:00.0`, `enp7s0`, web port 28080 because qwen-strata's site has 8080, ufw rule `28080@enp7s0`, GGUF files moved into destdir by the user beforehand, with the marker created by hand) stopped at "test failed: /health: HTTP 502" (the socket permissions, see "Facts"). After the correction the user ran it again at 23:13 over that state: active after 46 s, context 262144 in 4 slots, all tests passed (two 401 in the journal, the expected status codes in the nginx access log), about 14 tokens/s. The user then used the chat page from Firefox 153 on a Windows PC, without a key (five chats; `/props`, `/v1/models`, `/v1/chat/completions`, `/v1/streams/lookup` all 200 in the access log), and ran `--uninstall` at 00:00, which removed everything it should (unit, site, `/etc/qwen4`, `/var/cache/qwen4`, `/run/qwen4-llama`, destdir; nginx still runs). The installer's terminal output was never seen; the state was read from `systemctl`, the journal, the nginx logs and the open ports.

**qwen4 is not installed now.** The service user `qwen4` (home `/opt/qwen4`) is left, as designed. No GGUF files are left (they were in destdir), so the next installation downloads them again (36.2 GB for the default, a few minutes on this line). What is left in `~/.cache/qwen4-installer-trial/` (about 6 GB): llama.cpp b13007 `cpu` and `cuda12` (`b13007-cpu`, `b13007-cuda12`, archives in `dl13007`), the chat page of b13007 (`ui13007`), the b13002 builds and `mmproj-BF16.gguf`. For an installation with GGUF files put into destdir beforehand, `sudo touch /opt/qwen4/.qwen4-installation` is needed too: without the marker, `preflight` refuses a destdir that is not empty.

Without root one can read: `systemctl status qwen4`, `journalctl -u qwen4`, `/etc/qwen4/install.conf`, the unit file, the nginx site, `/var/log/nginx/error.log` and `access.log` (group `adm`; the access log shows the status of every request with its `Referer`), `ss -ltn`, `nvidia-smi`, and through the web server `/health`, `/` (with `--compressed`) and the 401 of `/v1/models`. Not readable: the API key (both files), the socket (mode 0770), `ufw status`; `nginx -t` fails for a normal user whatever the configuration.

The development machine: Ryzen 9 3950X, 121 GiB RAM, GTX 1070 8 GB (compute capability 6.1, so `cuda12`) plus a GT 710 that the NVIDIA driver does not handle (the installer lists it as a second NVIDIA GPU with unknown memory and asks which GPUs to use), ufw active, four network interfaces, nginx 1.28.3 running as `www-data`. Installed there on 2026-12-05: plamo-3-translate (running; it takes about 7 GB of the GPU, so qwen4 will run almost entirely from RAM unless it is stopped) and qwen-strata (its nginx site listens on TCP 8080 on 127.0.0.1 and `enp7s0`, ufw rule `8080@enp7s0`; there is also a `qwen-strata-uncensored.service`, which no installer in the sibling directories writes and which this installer does not know; its own `Conflicts=` names `qwen4.service`, so starting one stops the other, but this installer does not stop and disable it). **So TCP 8080 is taken there: the installer will ask for another web server port**, and a new ufw rule is needed for it.

Still to do with the user (who runs the `sudo` commands), in this order; record the results in the README ("Verification", the "Status" note, "Known limitations"):

1. Done on 2026-12-05/06 (see the history above): an installation as root in the present form, the chat page from a browser on another PC without a key, `--uninstall`. Not looked at: `sudo ufw status` after the uninstall (the rule `28080@enp7s0` should be gone), `curl http://<server>:<port>/v1/models` from another host (401), whether apt had anything to install.
2. A re-run with the same settings on an existing installation (in place; the API key must not change).
3. A coding agent from another host, through both APIs, with the key; the chat page on a phone; a re-run with `--web-api-key` (the page asks for the key) and back.
4. A re-run with another `--quant` of the same table type (the table file is linked, the old directory offered for deletion), and one with another `--web-port` and `--interfaces` (ufw rule removed and added).
5. A reboot with plamo-3-translate enabled: `qwen4` starts only after `plamo-3-translate-llama.service` has loaded its model.

Not possible on the development machine: Vulkan, ROCm, `cuda13` on a supported GPU, several usable GPUs, glm-maya and deepseek-maya (not installed there), a machine with little RAM.

Open questions, not decided: whether the default context floor of 262144 is the right trade-off on small GPUs (measured on the GTX 1070 with b13002: 23 tokens/s at 131072, 14 at 262144, 10 at 1048576); whether `--moe-cache-mib` helps when the model does not fit in the GPU memory; whether nginx should pass on the WebSocket endpoint `/v1/realtime` (it does not; that needs `Upgrade` handling); whether an installation of the earlier form needs a migration path (none was kept: nobody but the development machine had one, and it was uninstalled).
