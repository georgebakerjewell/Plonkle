# Builds index.html from src/plonkle.src.html by inlining the word list.
from pathlib import Path
root = Path(__file__).parent
src = (root / "src/plonkle.src.html").read_text()
words = (root / "src/words.json").read_text()
(root / "index.html").write_text(src.replace("__WORDS__", words))
print("Built index.html")
