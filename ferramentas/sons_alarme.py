"""Gera os sons do app Alarme Gaiolas (WAV mono 16 bits, sem bibliotecas).
Cada trecho tem um número inteiro de ciclos, então o som repete em loop sem estalo.
Uso: python sons_alarme.py <pasta res/raw>
"""
import math
import struct
import sys
import wave

TAXA = 22050


def tom(freq, seg, vol=0.85):
    """Onda 'quase quadrada' (fundamental + 3ª + 5ª harmônica): mais alta e cortante que um seno puro."""
    n = int(round(seg * TAXA))
    out = []
    for i in range(n):
        t = i / TAXA
        v = (math.sin(2 * math.pi * freq * t)
             + math.sin(2 * math.pi * 3 * freq * t) / 3
             + math.sin(2 * math.pi * 5 * freq * t) / 5) / 1.25
        out.append(v * vol)
    return out


def silencio(seg):
    return [0.0] * int(round(seg * TAXA))


def salvar(caminho, amostras):
    with wave.open(caminho, 'wb') as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(TAXA)
        w.writeframes(b''.join(struct.pack('<h', int(max(-1, min(1, a)) * 32767)) for a in amostras))


def main():
    pasta = sys.argv[1]
    # Sirene "hi-lo" (dois tons alternando, tipo bombeiro): 650 Hz e 950 Hz, 0,4 s cada
    # 650*0,4 = 260 ciclos e 950*0,4 = 380 ciclos: emenda sem estalo.
    sirene = (tom(650, 0.4) + tom(950, 0.4)) * 3
    salvar(f'{pasta}/sirene.wav', sirene)
    # Bipe de despertador: 4 bipes curtos de 2000 Hz (200 ciclos em 0,1 s) e uma pausa
    bipe = []
    for _ in range(4):
        bipe += tom(2000, 0.1, 0.9) + silencio(0.07)
    bipe += silencio(0.45)
    salvar(f'{pasta}/bipe.wav', bipe)
    print('ok', len(sirene) / TAXA, 's sirene,', len(bipe) / TAXA, 's bipe')


if __name__ == '__main__':
    main()
