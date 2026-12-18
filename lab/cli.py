"""Small administrative commands for a self-hosted OpenPocketPro instance."""
import argparse
import getpass
import os
import sqlite3
import sys
from pathlib import Path

from argon2 import PasswordHasher


def reset_password():
    db_path = Path(os.getenv("POCKET_DATA", "./data")) / "library.sqlite3"
    if not db_path.is_file():
        print(f"Database not found: {db_path}", file=sys.stderr)
        return 1
    password = getpass.getpass("New administrator password (12+ characters): ")
    confirm = getpass.getpass("Confirm password: ")
    if not 12 <= len(password) <= 1024:
        print("Password must be 12–1024 characters.", file=sys.stderr)
        return 2
    if password != confirm:
        print("Passwords do not match.", file=sys.stderr)
        return 2
    hasher = PasswordHasher(time_cost=3, memory_cost=65536, parallelism=2)
    with sqlite3.connect(db_path) as db:
        if not db.execute("SELECT 1 FROM users WHERE id=1").fetchone():
            print("Administrator setup has not been completed.", file=sys.stderr)
            return 1
        db.execute("UPDATE users SET password_hash=? WHERE id=1", (hasher.hash(password),))
        db.execute("DELETE FROM sessions")
        db.commit()
    print("Administrator password reset. All existing sessions were revoked.")
    return 0


def main():
    parser = argparse.ArgumentParser(prog="openpocketpro")
    parser.add_argument("command", choices=["reset-admin-password"])
    if parser.parse_args().command == "reset-admin-password":
        raise SystemExit(reset_password())


if __name__ == "__main__":
    main()
