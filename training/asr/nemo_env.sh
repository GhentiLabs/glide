# Source this on the pod: installs NeMo once, then activates it. Used by runpod_speech.sh and cleanup/runpod_cleanup.sh.
if [ ! -x /root/nemo-speech/.venv/bin/python ]; then
  pip install -q --break-system-packages uv  # the image's system Python refuses plain pip installs
  git clone -q https://github.com/NVIDIA-NeMo/Speech.git /root/nemo-speech
  cd /root/nemo-speech
  uv venv -q --python 3.13 .venv
  UV_PROJECT_ENVIRONMENT=$PWD/.venv uv sync -q --extra asr --extra vllm --locked --no-install-project
  uv pip install -q --python .venv/bin/python --no-deps -e .
  uv pip install -q --python .venv/bin/python --no-deps av==19.0.2 opencv-python-headless==5.0.0.93
  uv pip install -q --python .venv/bin/python rapidfuzz openai
  cd - > /dev/null
fi
source /root/nemo-speech/.venv/bin/activate
