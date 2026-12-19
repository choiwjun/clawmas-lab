"""Count open action items ("- [ ]") in a Markdown note."""
import sys


def main(path):
    with open(path, encoding="utf-8") as f:
        n = sum(1 for line in f if line.lstrip().startswith("- [ ]"))
    print(n)


if __name__ == "__main__":
    main(sys.argv[1])
