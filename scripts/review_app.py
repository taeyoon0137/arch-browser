"""Run disposable review bundles that do not exercise app updates."""
from contextlib import contextmanager, suppress
import os
import signal
import subprocess


@contextmanager
def review_process(executable, *arguments, home, lldb=False, **options):
    """Start an isolated fixture or prepare its LLDB target without launching it."""
    # A temporary profile does not contain Chromium's app clone. Prevent it at launch.
    disabled = ["MacAppCodeSignClone"]
    args = []
    for argument in arguments:
        if argument.startswith("--disable-features="):
            disabled.extend(argument.split("=", 1)[1].split(","))
        elif argument != "--use-mock-keychain":
            args.append(argument)
    features = ",".join(dict.fromkeys(filter(None, disabled)))
    command = [str(executable), "--use-mock-keychain", "--disable-features=" + features, *args]
    if lldb:
        command = ["lldb", "--no-lldbinit", "--", *command]
    env = {**options.pop("env", os.environ), "CFFIXED_USER_HOME": str(home)}
    process = subprocess.Popen(command, env=env, start_new_session=True, **options)
    # Wait for normal exit in the caller. Only signal an unfinished run.
    try:
        yield process
    finally:
        if process.poll() is None:
            with suppress(ProcessLookupError):
                os.killpg(process.pid, signal.SIGTERM)
            try:
                process.wait(timeout=3)
            except subprocess.TimeoutExpired:
                with suppress(ProcessLookupError):
                    os.killpg(process.pid, signal.SIGKILL)
                process.wait()
