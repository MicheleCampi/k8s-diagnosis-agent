# Build from the repository root: docker build -f agent/Dockerfile -t diagnosis-agent:dev .
FROM python:3.13-slim
COPY agent/requirements.txt /app/requirements.txt
RUN pip install --no-cache-dir -r /app/requirements.txt
COPY agent/diagnose.py hack/mcpc.py /app/
USER 65532
ENTRYPOINT ["python3", "/app/diagnose.py"]
