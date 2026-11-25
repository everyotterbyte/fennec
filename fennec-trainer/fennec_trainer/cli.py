"""`fennec-train <base> <export-folder> --name NAME` -- argparse entry point."""

from __future__ import annotations

import argparse
import sys
from pathlib import Path

from .models import BASES


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        prog="fennec-train", description="Train a LoRA adapter on a Fennec training export on Modal, then package it "
        "for Fennec (docs/fine-tuning.md). Run the same command again to resume after an interruption.")
    parser.add_argument("base", choices=BASES)
    parser.add_argument("export", help="the folder Fennec's Export wrote; the latest holds every dictation")
    parser.add_argument("--name", required=True, help="adapter and package name")
    parser.add_argument("--trial-steps", type=int, default=0, help="only run this many steps to measure speed; saves nothing")
    args = parser.parse_args(argv)
    from . import gpu, package

    try:
        manifest = gpu.train(Path(args.export), args.base, args.name, trial_steps=args.trial_steps)
        if args.trial_steps:
            t = manifest["trial"]
            print(f"Trial: {t['seconds_per_take']} s per take, about {t['epoch_minutes']} min per epoch "
                  f"over {manifest['train_examples']} examples; GPU memory {t['gpu_memory_gb']} GB. Nothing saved.")
            return 0
        if manifest["best_epoch"] == 0:
            print(f"No epoch beat the base model on dev ({manifest['dev_wer']['0'] * 100:.1f}%); "
                  "no adapter saved, nothing packaged.")
            return 0
        heldout = manifest["heldout_wer"]
        print(f"Best dev WER {manifest['best_dev_wer'] * 100:.1f}% at epoch {manifest['best_epoch']} "
              f"(base {manifest['dev_wer']['0'] * 100:.1f}%). Held-out WER {heldout['adapter'] * 100:.1f}% "
              f"(base {heldout['base'] * 100:.1f}%).")
        if BASES[args.base]["family"] == "voxtral":
            fennecmodel = gpu.export_voxtral(args.name)
        else:
            fennecmodel = package.export_fennec(args.base, args.name)
    except (OSError, ValueError) as exc:
        print(exc)
        return 1
    print(f"Exported {fennecmodel}\nImport it in Fennec, then try it on fresh dictations.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
