"""Exercise migrations, publishing, downloads and avatars using a temporary HTTP server."""
import argparse
from pathlib import Path
import runpy


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("client", nargs="?", type=Path, help="Optional Swift update test executable")
    args = parser.parse_args()
    suite = runpy.run_path(str(Path(__file__).with_name("test-update-site.py")))
    suite["test_legacy"](str(args.client.resolve()) if args.client else None)


if __name__ == "__main__":
    main()
