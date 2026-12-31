FROM docker.io/library/python:3.12-slim
RUN pip install --no-cache-dir medallion==3.0.0 gunicorn==23.0.0
WORKDIR /data
EXPOSE 5000
CMD ["gunicorn", "-b", "0.0.0.0:5000", "medallion:load_app('/data/config.json')"]
