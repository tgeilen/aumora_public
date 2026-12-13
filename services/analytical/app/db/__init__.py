import os

import psycopg2


def _connect():
    if url := os.getenv("DATABASE_URL"):
        return psycopg2.connect(url)
    return psycopg2.connect(
        host=os.getenv("DATABASE_HOST", "localhost"),
        port=int(os.getenv("DATABASE_PORT", "5432")),
        user=os.getenv("DATABASE_USERNAME", "postgres"),
        password=os.getenv("DATABASE_PASSWORD", ""),
        dbname=os.getenv(
            "DATABASE_NAME",
            os.getenv("DATABASE_NAME_DEVELOPMENT", "rudi_backend_development"),
        ),
    )
