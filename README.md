# power-session

Compare power and energy across games, builds, and renders on Linux. Start a
session before the workload and stop it when the workload ends.

```sh
power-session start
# Run your workload.
power-session status    # Optional.
power-session stop
```

The report shows elapsed time, CPU package energy in Wh, and average and peak
sampled power in watts. When the hardware readings support a wall estimate, it
also shows estimated wall power and energy in kWh. Set a rate to include cost.

```sh
PW_RATE_PER_KWH=1.00 power-session stop
```

Enter the per-kWh consumption rate from your bill in your own currency,
including applicable taxes and surcharges. The reported cost uses that currency.

## Install

Requires Linux, Bash, standard command-line utilities including `flock` from
util-linux, and a readable RAPL package counter with its wrap limit. The default
counter is `/sys/class/powercap/intel-rapl:0/energy_uj`, which can also be the
package counter on AMD systems. Counter access depends on your kernel and system
permissions. The tool needs no root access when the counter is already readable.
GPU readings are optional and come from the Linux `amdgpu` driver.

```sh
make install
power-session help
```

`make install` links the script into `~/.local/bin`. Keep the checkout in place
and put that directory on your `PATH`. `make uninstall` removes the link.

## Read the report

- **CPU** reports the change in one RAPL package counter. The sampler tracks
  counter wraps by summing deltas between readings. The result covers the whole
  package during the session, including work from other processes. The sampled
  peak is the highest interval average among windows at least half the configured
  sampling interval. The report shows the window length. One package is tracked
  on multi-socket systems.
- **GPU** averages sampled power over time. Autodetection prefers AMD GPUs with
  fan sensors, which the driver exposes on discrete cards. It tries
  `power1_average` first, then `power1_input`. Brief spikes may fall between
  samples. A valid zero reading is displayed as `0.0 W`.
- **Wall** applies a board allowance and divides by PSU efficiency. A discrete
  reading is added to CPU power. An APU reading already covers CPU power and
  supplies the SoC contribution by itself. A CPU-only estimate explicitly marks
  the GPU as omitted. A reading of unknown scope is shown as `gpu/soc` and leaves
  the wall estimate unavailable. Check a wall estimate against a plug meter
  before relying on it for absolute energy use.

Elapsed time uses Linux uptime. If a CPU reading fails or a sampling gap is long
enough to hide a wrap at the tool’s 2,000 W package ceiling, `stop` reports an
error. A suspend can produce such a gap. For GPU dropouts and stalls, the report
linearly interpolates spans of up to 15 seconds between valid GPU readings and
reports the interpolated duration. A longer dropout or a gap without readings on
both sides leaves the GPU and wall totals unavailable. `status` shows recent CPU
power and the latest GPU reading. The background sampler runs independently of
`status` at the configured interval.

## Configuration

Set these on `start`. The session keeps the selected sensors, sampling interval,
and model settings through `status` and `stop`.

| Variable | Default | Meaning |
| --- | --- | --- |
| `PW_BOARD_W` | `30` | Watts allowed for RAM, drives, fans, motherboard, and VRM loss |
| `PW_PSU_EFF` | `0.90` | PSU efficiency, greater than zero and at most one |
| `PW_RAPL` | `/sys/class/powercap/intel-rapl:0/energy_uj` | Package energy counter in µJ |
| `PW_RANGE` | `max_energy_range_uj` beside the counter | Counter wrap limit in µJ |
| `PW_GPU` | Autodetect | GPU power sensor in µW. Set to an empty string to omit the GPU |
| `PW_GPU_SCOPE` | `auto` | Use `discrete` for a known discrete GPU, or `apu` for a known CPU-inclusive SoC sensor |
| `PW_SAMPLE_INTERVAL` | `5` | Seconds between readings. Small counter ranges can require a shorter interval |

For example, if you know the selected AMD sensor includes CPU power, start with
`PW_GPU_SCOPE=apu power-session start`.

Set `PW_STATE_DIR` to the same path for every command if you override it. The
default is `$XDG_RUNTIME_DIR/power-session`, or `/tmp/power-session-$UID` when
the runtime directory is unset. Only one session runs per state directory.

When a session has a timestamped log, `stop` archives the raw samples and
session settings before releasing the active session, even if validation fails.
It prints the saved sample path. Samples contain uptime in centiseconds, CPU
package energy in microjoules, and GPU power in microwatts. A dash marks an
unavailable reading.

Set `PW_LOG_DIR` at `stop` to override the archive location. The default is
`$XDG_STATE_HOME/power-session`, or `~/.local/state/power-session` when
`XDG_STATE_HOME` is unset. If the archive cannot be written, the active session
stays available for a retry. Set `PW_RATE_PER_KWH` at `stop` to print cost.

## Tests

```sh
make test
```

The tests use fake sysfs files to check the CLI, multi-wrap energy totals,
sensor failures, APU accounting, concurrent starts, and session cleanup.

## License

MIT. See [LICENSE](LICENSE).
