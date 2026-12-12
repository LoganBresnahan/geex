# geex ships no grammar or theme (ADR-0040): the fixture ones are installed into the test data
# directory (the app's `data_dir` under test), afresh each run, as a user would have them.
data_dir = Application.fetch_env!(:geex, :data_dir)
File.rm_rf!(data_dir)
Geex.Fixtures.install(data_dir)
Geex.Installed.refresh()

# Both are this run's own (config/config.exs names them for its OS process): gone when it ends.
ExUnit.after_suite(fn _ ->
  File.rm_rf(data_dir)
  File.rm(Application.fetch_env!(:geex, :settings_path))
end)

# How long a test waits for a message (`assert_receive`) or for something to hold
# (`Geex.Wait.until/2`) before it fails: 30 s, not ExUnit's 100 ms. A test that passes waits no
# longer than it must, and on a machine with no time to spare even `git ls-files` can take more
# than 5 s, so no test sets a shorter one of its own (ADR-0057 §3).
#
# The tests that watch a real directory need `inotifywait` (inotify-tools); without it they're
# left out, and ExUnit says how many.
inotify = if System.find_executable("inotifywait"), do: [], else: [:inotify]

# BUG-27's tests make a shell's process group on cue with `setsid` (util-linux); without it they're
# left out too.
setsid = if System.find_executable("setsid"), do: [], else: [:setsid]

# A deep run (`GEEX_PROPERTY_RUNS`, config/runtime.exs) takes a property 100 times as many cases,
# so ExUnit's 60 s per test is its limit, not the code's: the long-line and undo-step properties
# take 25–55 s each there, more on a loaded machine, and one past 60 s failed a deep run now and
# then with no counterexample to show. A deep run gives each test 20 minutes; the default run
# keeps 60 s, where a hang still fails fast.
timeout =
  if Application.get_env(:stream_data, :max_runs, 100) > 100, do: 20 * 60_000, else: 60_000

ExUnit.start(assert_receive_timeout: 30_000, exclude: inotify ++ setsid, timeout: timeout)
