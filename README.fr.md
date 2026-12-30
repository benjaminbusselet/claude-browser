# claude-browser

**Gère les conversations de Claude Code depuis le terminal, sans laisser de restes, en un seul script shell.**

[English version](README.md)

> État : **0.1.0**. Testé sur macOS 27.2.1 avec Claude Code 2.1.323. Commence par `--dry-run`.

## Ce qu'il fait

| Commande | Action |
|---|---|
| `conv-list` | Liste les conversations (date, projet, résumé), puis en reprend une ou en supprime. Comme sans argument |
| `traces` | Efface les restes qui n'appartiennent à aucune conversation, après un jour : dossiers temporaires, données de session, dossiers `~/.claude-empty-*` vides, journaux de tests GitHub. `--auto` : sans question |
| `controle debut\|fin` | Pour les hooks de Claude Code : oblige Claude à effacer ou à signaler les fichiers créés pendant une réponse |
| `lang en/fr` | Langue de l'interface (anglais par défaut) |

`./claude-browser.sh -h` affiche la liste complète. Supprimer une conversation efface aussi ses dossiers temporaires et ses données de session. Une conversation ouverte n'est jamais supprimée.

## Sécurité

- **Corbeille, pas suppression** : conversations et historiques vont à la Corbeille. Seules les données temporaires sont supprimées directement.
- **Confirmation** : chaque action liste ce qu'elle touche et demande avant d'agir.
- **Simulation** : `./claude-browser.sh --dry-run <commande>` ne modifie rien.
- **Ferme Claude Code avant** : un avertissement s'affiche s'il semble ouvert.

## Prérequis

- macOS avec le `bash` 3.2 intégré.
- [`jq`](https://jqlang.org) pour `conv-list`.

## Installation

```sh
git clone https://github.com/benjaminbusselet/claude-browser.git
cd claude-browser
./claude-browser.sh            # conversations
```

Raccourci facultatif dans `~/.zshrc` : `alias browser='/chemin/vers/claude-browser/claude-browser.sh'`

Hooks facultatifs dans `~/.claude/settings.json` : [exemple](README.md#install).

## Limites connues

- Les commandes lisent l'organisation interne de `~/.claude`, vérifiée avec Claude Code 2.1.323. Une autre version peut l'avoir changée (un avertissement s'affiche).

## Tests

```sh
tests/run-tests.sh
```

Chaque test tourne dans un dossier perso temporaire, avec de fausses conversations : ton Mac n'est jamais touché.

## Licence

[MIT](LICENSE). Sans lien avec Anthropic. Claude est une marque d'Anthropic.
