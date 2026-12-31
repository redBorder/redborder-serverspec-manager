FROM docker.io/library/python:3.12-slim
COPY mocks.py /mocks.py
EXPOSE 5514/tcp 5514/udp 8084
CMD ["python3", "-u", "/mocks.py"]
