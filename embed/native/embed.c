// Files of the repo that the program carries; Blood has no #embed yet.
#include <stddef.h>
#include <stdint.h>
#include <string.h>

static const uint8_t SCHEMA[] = {
#embed "../../db/schema.sql"
};

static const uint8_t SKILL[] = {
#embed "../../assets/skill/SKILL.md"
};

static const uint8_t THEME_NEUTRAL[] = {
#embed "../../assets/themes/neutral.css"
};
static const uint8_t THEME_SORBET[] = {
#embed "../../assets/themes/sorbet.css"
};
static const uint8_t THEME_TERMINAL[] = {
#embed "../../assets/themes/terminal.css"
};
static const uint8_t THEME_EDITORIAL[] = {
#embed "../../assets/themes/editorial.css"
};

static const uint8_t FONT_UPRIGHT[] = {
#embed "../../assets/fonts/InterVariable.ttf"
};
static const uint8_t FONT_ITALIC[] = {
#embed "../../assets/fonts/InterVariable-Italic.ttf"
};
static const uint8_t FONT_EMOJI[] = {
#embed "../../assets/fonts/NotoColorEmoji-COLRv1.ttf"
};
static const uint8_t FONT_FUNNEL[] = {
#embed "../../assets/fonts/FunnelDisplay-Variable.ttf"
};

static const uint8_t TOUR_SECTION[] = {
#embed "../../assets/welcome/section.html"
};
static const uint8_t TOUR_WELCOME[] = {
#embed "../../assets/welcome/welcome.html"
};
static const uint8_t TOUR_TITLE[] = {
#embed "../../assets/welcome/title.html"
};
static const uint8_t TOUR_COLOR[] = {
#embed "../../assets/welcome/color.html"
};
static const uint8_t TOUR_AGENT[] = {
#embed "../../assets/welcome/agent.html"
};
static const uint8_t TOUR_PROJECT[] = {
#embed "../../assets/welcome/project.html"
};

static const struct { const uint8_t *bytes; size_t len; } ASSETS[] = {
    {SCHEMA, sizeof SCHEMA},
    {SKILL, sizeof SKILL},
    {THEME_NEUTRAL, sizeof THEME_NEUTRAL},
    {THEME_SORBET, sizeof THEME_SORBET},
    {THEME_TERMINAL, sizeof THEME_TERMINAL},
    {THEME_EDITORIAL, sizeof THEME_EDITORIAL},
    {FONT_UPRIGHT, sizeof FONT_UPRIGHT},
    {FONT_ITALIC, sizeof FONT_ITALIC},
    {FONT_EMOJI, sizeof FONT_EMOJI},
    {FONT_FUNNEL, sizeof FONT_FUNNEL},
    {TOUR_SECTION, sizeof TOUR_SECTION},
    {TOUR_WELCOME, sizeof TOUR_WELCOME},
    {TOUR_TITLE, sizeof TOUR_TITLE},
    {TOUR_COLOR, sizeof TOUR_COLOR},
    {TOUR_AGENT, sizeof TOUR_AGENT},
    {TOUR_PROJECT, sizeof TOUR_PROJECT},
};

size_t dz_embed_len(uint32_t id) {
    if (id >= sizeof ASSETS / sizeof *ASSETS) return 0;
    return ASSETS[id].len;
}

void dz_embed_copy(uint32_t id, uint8_t *out, size_t cap) {
    if (id >= sizeof ASSETS / sizeof *ASSETS) return;
    size_t len = ASSETS[id].len;
    memcpy(out, ASSETS[id].bytes, cap < len ? cap : len);
}
