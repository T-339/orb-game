"""Peggle-board versions of the court avatars: the same close-up, without the big suit pip beside the head
(on the board the suit colour and the player's name are enough). Aces keep their icon, which is the picture.
Writes 128 px PNGs into ../../web/avatars/board/."""
import os
from PIL import Image
import deck

OUT = os.path.join(os.path.dirname(__file__), '..', '..', 'web', 'avatars', 'board')
os.makedirs(OUT, exist_ok=True)
for s, cfg in deck.SUITS.items():
    for rank in deck.COURT:
        top = Image.open(deck.COURT[rank]).convert('RGB')
        deck.erase_pips(top)
        deck.recolour(top, cfg)
        deck.ink_letter(top, deck.INDEX, cfg['ink'])
        face = deck.assemble(top)
        deck.stamp_pips(face, cfg, [(deck.CORNER, 0.95)])   # corner pip only: it sits outside the avatar crop
        deck.avatar(face, cfg).resize((128, 128), Image.LANCZOS).save(os.path.join(OUT, f'avatar_{rank}_{s}.png'))
    print('board avatars', s)
