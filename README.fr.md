# claude-tools

**Gère les conversations et les caches de Claude Code depuis le terminal, en un seul script shell.**

[English version](README.md)

> État : **0.1.0**. Testé sur macOS 27.2.1 avec Claude Code 2.1.323. Commence par `--dry-run`.

## Ce qu'il fait

| Commande | Action |
|---|---|
| `conv-list` | Liste les conversations (date, projet, résumé), puis en reprend une ou en met à la Corbeille |
| `conv --all` | Met toutes les conversations à la Corbeille |
| `claude-cache` | Vide `cache/`, `debug/`, `backups/` et le dossier temporaire de Claude Code |
| `traces` | Efface les fichiers temporaires inactifs depuis un jour : dossiers de session de Claude Code, dossiers `~/.claude-empty-*` vides, journaux de tests GitHub. Les sessions ouvertes sont gardées. `--auto` : sans question, pour un hook `SessionStart` ou `SessionEnd` |
| `lang en/fr` | Langue de l'interface (anglais par défaut) |

`./claude-tools.sh -h` affiche la liste complète. Sans argument, un menu au clavier s'ouvre.

## Sécurité

- **Corbeille, pas suppression** : conversations et historiques vont à la Corbeille. Seuls les caches et les fichiers temporaires sont supprimés directement.
- **Confirmation** : chaque action liste ce qu'elle touche et demande avant d'agir.
- **Simulation** : `./claude-tools.sh --dry-run <commande>` ne modifie rien.
- **Ferme Claude Code avant** (sauf pour `traces`) : un avertissement s'affiche s'il semble ouvert.

## Prérequis

- macOS avec le `bash` 3.2 intégré.
- [`jq`](https://jqlang.org) pour `conv-list`.

## Installation

```sh
git clone https://github.com/benjaminbusselet/claude-tools.git
cd claude-tools
./claude-tools.sh            # menu au clavier
```

Raccourci facultatif dans `~/.zshrc` : `alias tools='/chemin/vers/claude-tools/claude-tools.sh'`

## Limites connues

- Les commandes lisent l'organisation interne de `~/.claude`, vérifiée avec Claude Code 2.1.323. Une autre version peut l'avoir changée (un avertissement s'affiche).

## Tests

```sh
tests/run-tests.sh
```

Chaque test tourne dans un dossier perso temporaire, avec de fausses conversations : ton Mac n'est jamais touché.

## Licence

[MIT](LICENSE). Sans lien avec Anthropic. Claude est une marque d'Anthropic.
