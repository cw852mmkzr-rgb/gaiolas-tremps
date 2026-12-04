"""Gera os ícones do app com o letreiro da Tremps (sem bibliotecas externas).
Uso: python icones_tremps.py <logo-tremps.svg> <pasta-saida>
"""
import re
import sys
import zlib
import struct

FUNDO = (0x0A, 0x0D, 0x12)
VERDE = (0x00, 0xE8, 0x7A)
SS = 4  # supersampling por eixo


def ler_path(arq):
    s = open(arq, encoding='utf-8').read()
    d = re.search(r' d="([^"]+)"', s).group(1)
    toks = re.findall(r'[MQZ]|-?\d+(?:\.\d+)?', d)
    polys, cur, i, pos = [], None, 0, (0.0, 0.0)
    while i < len(toks):
        t = toks[i]
        if t == 'M':
            pos = (float(toks[i + 1]), float(toks[i + 2]))
            cur = [pos]
            i += 3
        elif t == 'Q':
            cx, cy, x, y = map(float, toks[i + 1:i + 5])
            x0, y0 = pos
            for k in range(1, 9):
                u = k / 8
                a, b, c = (1 - u) ** 2, 2 * (1 - u) * u, u * u
                cur.append((a * x0 + b * cx + c * x, a * y0 + b * cy + c * y))
            pos = (x, y)
            i += 5
        elif t == 'Z':
            polys.append(cur)
            i += 1
        else:
            raise ValueError(t)
    return polys


def bbox(polys):
    xs = [p[0] for q in polys for p in q]
    ys = [p[1] for q in polys for p in q]
    return min(xs), min(ys), max(xs), max(ys)


def gerar(polys, S, raio_frac, largura_frac):
    """Devolve lista de linhas RGBA (bytes) do ícone S x S."""
    x0, y0, x1, y1 = bbox(polys)
    esc = S * largura_frac / (x1 - x0)
    ox = (S - (x1 - x0) * esc) / 2 - x0 * esc
    oy = (S - (y1 - y0) * esc) / 2 - y0 * esc
    # arestas em coordenadas de subpixel
    N = S * SS
    arestas = []
    for q in polys:
        pts = [((x * esc + ox) * SS, (y * esc + oy) * SS) for x, y in q]
        for (ax, ay), (bx, by) in zip(pts, pts[1:] + pts[:1]):
            if ay != by:
                arestas.append((ax, ay, bx, by))
    por_linha = [[] for _ in range(N)]
    for e in arestas:
        ya, yb = min(e[1], e[3]), max(e[1], e[3])
        for r in range(max(0, int(ya)), min(N, int(yb) + 2)):
            por_linha[r].append(e)
    cob_logo = [[0] * S for _ in range(S)]
    cob_fundo = [[0] * S for _ in range(S)]
    R = raio_frac * N
    for r in range(N):
        yc = r + 0.5
        # fundo com cantos arredondados: faixa [xa, xb) nesta linha
        if R > 0:
            dy = max(0.0, R - yc, yc - (N - R))
            dx = R - (R * R - dy * dy) ** 0.5 if dy > 0 else 0.0
        else:
            dx = 0.0
        xa, xb = dx, N - dx
        lin_f = cob_fundo[r // SS]
        for px in range(int(xa) // SS, min(S, int(xb) // SS + 1)):
            a = max(xa, px * SS)
            b = min(xb, (px + 1) * SS)
            if b > a:
                lin_f[px] += (b - a)
        # letreiro (par-ímpar)
        xs = []
        for ax, ay, bx, by in por_linha[r]:
            if (ay <= yc < by) or (by <= yc < ay):
                xs.append(ax + (yc - ay) * (bx - ax) / (by - ay))
        xs.sort()
        lin = cob_logo[r // SS]
        for k in range(0, len(xs) - 1, 2):
            a, b = max(0.0, xs[k]), min(float(N), xs[k + 1])
            pa, pb = int(a) // SS, min(S - 1, int(b) // SS)
            for px in range(pa, pb + 1):
                s0, s1 = max(a, px * SS), min(b, (px + 1) * SS)
                if s1 > s0:
                    lin[px] += (s1 - s0)
    total = SS * SS
    linhas = []
    for y in range(S):
        row = bytearray()
        for x in range(S):
            af = min(1.0, cob_fundo[y][x] / total)
            al = min(1.0, cob_logo[y][x] / total) * (1.0 if af > 0 else 0.0)
            # cor = verde sobre fundo; alfa = fundo
            cor = [round(VERDE[i] * al + FUNDO[i] * (1 - al)) for i in range(3)]
            row += bytes(cor + [round(af * 255)])
        linhas.append(bytes(row))
    return linhas


def png(arq, linhas, S):
    raw = b''.join(b'\x00' + l for l in linhas)
    def chunk(t, d):
        c = struct.pack('>I', len(d)) + t + d
        return c + struct.pack('>I', zlib.crc32(t + d) & 0xffffffff)
    with open(arq, 'wb') as f:
        f.write(b'\x89PNG\r\n\x1a\n')
        f.write(chunk(b'IHDR', struct.pack('>IIBBBBB', S, S, 8, 6, 0, 0, 0)))
        f.write(chunk(b'IDAT', zlib.compress(raw, 9)))
        f.write(chunk(b'IEND', b''))


def main():
    svg, saida = sys.argv[1], sys.argv[2]
    polys = ler_path(svg)
    png(f'{saida}/icone-192.png', gerar(polys, 192, 0.18, 0.80), 192)
    png(f'{saida}/icone-512.png', gerar(polys, 512, 0.18, 0.80), 512)
    # maskable: fundo inteiro (o sistema recorta) e letreiro dentro da zona segura (círculo de 80%)
    png(f'{saida}/icone-maskable-512.png', gerar(polys, 512, 0.0, 0.70), 512)
    x0, y0, x1, y1 = bbox(polys)
    print('ok', len(polys), 'contornos; bbox', [round(v, 1) for v in (x0, y0, x1, y1)])


if __name__ == '__main__':
    main()
