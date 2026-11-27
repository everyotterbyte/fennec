"""`python -m fennec_trainer.deploy --app NAME`: deploys the training interface
(server.py) to Modal under NAME, with the bearer secret from the environment
variable FENNEC_TRAINER_SECRET, and prints its URL. Modal's own credentials
come from its usual places (MODAL_TOKEN_ID and MODAL_TOKEN_SECRET, or
~/.modal.toml). Needs this project's dependencies, not the `train` extra."""

from __future__ import annotations

import argparse
import os
import re
import sys


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(prog="python -m fennec_trainer.deploy", description=__doc__)
    parser.add_argument("--app", required=True, help="the Modal app's name, e.g. fennec-server")
    args = parser.parse_args(argv)
    # Session volumes are named <app>-<session_id>, within Modal's 64 characters.
    if not re.fullmatch(r"[a-z0-9][a-z0-9-]{0,19}", args.app) or args.app == "fennec-trainer":
        print("--app must be 1-20 lowercase letters, digits or '-', and not the CLI's fennec-trainer", file=sys.stderr)
        return 1
    if len(os.environ.get("FENNEC_TRAINER_SECRET", "")) < 32:
        print("Set FENNEC_TRAINER_SECRET to a random secret of at least 32 characters", file=sys.stderr)
        return 1
    os.environ["FENNEC_TRAINER_APP"] = args.app
    from . import server

    server.app.deploy(name=args.app)
    print(server.Api.get_url())
    return 0


if __name__ == "__main__":
    sys.exit(main())
