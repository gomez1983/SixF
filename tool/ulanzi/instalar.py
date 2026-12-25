"""Instala o plugin SixF Atalhos e a tela de atalhos no Ulanzi Deck D200X.

Uso:  python tool/ulanzi/instalar.py            (com o Ulanzi Studio fechado)
      python tool/ulanzi/instalar.py --raiz DIR (ensaio numa copia da pasta UlanziDeck)

Troca a tecla 5 da fileira 2 da pagina 1 pela pasta de atalhos do SixF. Antes,
copia o perfil para %LOCALAPPDATA%\\UlanziDeck-backup. Rodar de novo atualiza o
plugin e os icones das teclas do SixF, sem mexer na posicao delas.
"""
import argparse
import copy
import datetime
import json
import os
import shutil
import subprocess
import sys
import uuid
from pathlib import Path

PERFIL = "09f936ec-8a1d-4dd6-822a-1e8e9413fb22.ulanziProfile"
PAGINA_1 = "feecc788-3526-4ff1-8fa3-cf9c6e863bdb"
PASTA_MODELO = "288d56fa-ff36-4a36-811f-52de18709571"  # pasta AI
TECLA = "4_1"
PLUGIN = "com.andre.sixf.ulanziPlugin"
UUID = "com.ulanzi.ulanzideck.sixflocal"
PAGINA_SIXF = "51cf0000-a7a1-4405-9d20-0d200a5f1c01"

# coluna_fileira -> acao do plugin (fileira 1 = 0)
TECLAS = {
    "1_0": "power", "2_0": "up", "3_0": "home", "4_0": "source1",
    "0_1": "back", "1_1": "left", "2_1": "ok", "3_1": "right", "4_1": "source2",
    "0_2": "device", "1_2": "youtube", "2_2": "down",
}
GIRATORIOS = {"2_3": "volume", "3_3": "channel"}


def ler(p):
    return json.loads(p.read_text(encoding="utf-8"))


def gravar(p, dados):
    tmp = p.with_suffix(".tmp")
    tmp.write_text(json.dumps(dados, ensure_ascii=False, separators=(",", ":")), encoding="utf-8")
    os.replace(tmp, p)


def acoes(pagina, tipo):
    return next(c["Actions"] for c in pagina["Controllers"] if c["Type"] == tipo)


def imagem(origem, destino_pagina):
    pasta = destino_pagina / "Images"
    pasta.mkdir(parents=True, exist_ok=True)
    nome = "sixf_" + origem.name if not origem.name.startswith(("sixf_", "btn_", "user_")) else origem.name
    shutil.copyfile(origem, pasta / nome)
    return {"Icon": (pasta / nome).as_posix(), "IconRel": "Images/" + nome}


def clonar(acao, origem, destino):
    nova = copy.deepcopy(acao)
    nova["ActionID"] = str(uuid.uuid4())
    for v in nova.get("ViewParam", []):
        if v.get("IconRel"):
            v.update(imagem(origem / v["IconRel"], destino))
    return nova


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--raiz", type=Path)
    args = ap.parse_args()
    raiz = args.raiz or Path(os.environ["APPDATA"]) / "Ulanzi" / "UlanziDeck"
    if not args.raiz:
        lista = subprocess.run(["tasklist", "/FI", "IMAGENAME eq UlanziDeck.exe"], capture_output=True).stdout
        if b"UlanziDeck.exe" in lista:
            sys.exit("Feche o Ulanzi Studio antes: ele regrava o perfil ao sair.")

    fonte = Path(__file__).resolve().parent / PLUGIN
    manifesto = ler(fonte / "manifest.json")
    paginas = raiz / "ProfilesV2" / PERFIL / "Profiles"
    pagina1 = ler(paginas / PAGINA_1 / "manifest.json")
    atual = acoes(pagina1, "Keypad")[TECLA]
    instalada = atual.get("ActionParam", {}).get("ProfileUUID") == PAGINA_SIXF
    if not instalada and atual["Action"] != "com.ulanzi.ulanzideck.system.hotkey":
        sys.exit(f"A tecla {TECLA} nao e mais a Captura de tela ({atual['Name']}). Nada foi alterado.")

    carimbo = datetime.datetime.now().strftime("%Y-%m-%d_%H%M%S")
    base = raiz.parent / "backup" if args.raiz else Path(os.environ["LOCALAPPDATA"]) / "UlanziDeck-backup"
    backup = base / f"{carimbo}-sixf-atalhos"
    shutil.copytree(raiz / "ProfilesV2", backup / "ProfilesV2")
    print("Backup:", backup)

    shutil.copytree(fonte, raiz / "Plugins" / PLUGIN, dirs_exist_ok=True)
    print("Plugin:", raiz / "Plugins" / PLUGIN)
    nova = paginas / PAGINA_SIXF
    origem1, modelo_dir = paginas / PAGINA_1, paginas / PASTA_MODELO
    atalhos = fonte / "assets" / "atalhos.gif"

    def do_plugin(nome):
        a = next(x for x in manifesto["Actions"] if x["UUID"] == f"{UUID}.{nome}")
        return {
            "Action": a["UUID"], "ActionID": str(uuid.uuid4()), "ActionParam": {},
            "LinkedTitle": True, "Name": a["Name"],
            "Plugin": {"Name": manifesto["Name"], "UUID": UUID, "Version": manifesto["Version"]},
            "ViewParam": [{**imagem(fonte / s["Image"], nova), "Name": s["Name"], "Text": ""} for s in a["States"]],
        }

    if instalada:
        pagina = ler(nova / "manifest.json")
        for controle in pagina["Controllers"]:
            for acao in controle["Actions"].values():
                if acao["Action"].startswith(UUID + "."):
                    atualizada = do_plugin(acao["Action"].rsplit(".", 1)[1])
                    acao.update({k: atualizada[k] for k in ("Name", "Plugin", "ViewParam")})
        gravar(nova / "manifest.json", pagina)
        atual["ViewParam"] = [imagem(atalhos, origem1)]
        gravar(origem1 / "manifest.json", pagina1)
        print("Teclas do SixF atualizadas em", nova)
        return

    modelo = ler(modelo_dir / "manifest.json")
    mk = acoes(modelo, "Keypad")
    teclado = {p: clonar(mk[p], modelo_dir, nova) for p in ("0_0", "0_3", "1_3")}
    teclado["3_2"] = clonar(acoes(pagina1, "Keypad")["3_2"], origem1, nova)
    teclado.update({p: do_plugin(n) for p, n in TECLAS.items()})
    giros = {p: do_plugin(n) for p, n in GIRATORIOS.items()}
    giros["4_3"] = clonar(acoes(pagina1, "Encoder")["4_3"], origem1, nova)
    gravar(nova / "manifest.json", {
        "Controllers": [{"Actions": giros, "Type": "Encoder"}, {"Actions": dict(sorted(teclado.items())), "Type": "Keypad"}],
        "Icon": "", "Name": "",
    })

    pasta = copy.deepcopy(mk["0_0"])
    pasta.update({
        "Action": "com.ulanzi.ulanzideck.page.folder", "ActionID": str(uuid.uuid4()),
        "ActionParam": {"ProfileUUID": PAGINA_SIXF}, "Name": "创建文件夹",
        "ViewParam": [imagem(atalhos, origem1)],
    })
    acoes(pagina1, "Keypad")[TECLA] = pasta
    gravar(origem1 / "manifest.json", pagina1)
    print("Tela de atalhos criada em", nova)


if __name__ == "__main__":
    main()
