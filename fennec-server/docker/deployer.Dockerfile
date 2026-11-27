# The deployer (docker/deployer.py): fennec-trainer's code as this server ships it, with its own
# dependencies but not the `train` extra (no torch), to deploy its training interface to Modal.
# The trainer comes from the build context `trainer` (compose.yaml: ../fennec-trainer); its
# pyproject.toml and uv.lock sit beside the package, as its Modal images are built from them.
FROM python:3.12.12-slim
COPY --from=ghcr.io/astral-sh/uv:0.11.16 /uv /usr/local/bin/uv
WORKDIR /trainer
COPY --from=trainer pyproject.toml uv.lock ./
RUN uv export --frozen --no-dev --no-emit-project --no-hashes > /tmp/requirements.txt \
 && uv pip install --system --no-cache -r /tmp/requirements.txt
COPY --from=trainer fennec_trainer ./fennec_trainer
# The shipped version: the package's own, and a digest of the code, so any change deploys again.
RUN find fennec_trainer -name __pycache__ -prune -o -type f -name '*.py' -print | sort | xargs cat pyproject.toml uv.lock | sha256sum | cut -c1-12 > /tmp/digest \
 && echo "$(python -c 'import fennec_trainer; print(fennec_trainer.__version__)')+$(cat /tmp/digest)" > VERSION
COPY docker/deployer.py /deployer.py
ENTRYPOINT ["python", "/deployer.py"]
