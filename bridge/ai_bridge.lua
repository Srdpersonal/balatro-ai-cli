-- Balatro AI Bridge v0.1 (Pure Fair Mode - No Cheats)
-- Injected via main.lua: require "ai/bridge"
-- Exposes a local TCP JSON-Lines RPC server on 127.0.0.1:12346 (or BALATRO_BRIDGE_PORT).

local json = require("ai/json")
local ok_sock, socket = pcall(require, "socket")

local Bridge = {
    version = "0.2.0",
    host = "127.0.0.1",
    port = tonumber(os.getenv("BALATRO_BRIDGE_PORT") or "12346") or 12346,
    server = nil,
    clients = {},
    buffers = {},
    started = false,
    start_error = nil,
    show_badge = true,
    last_action = nil,
    last_action_timer = 0,
    req_count = 0,
    font = nil,
    font_failed = false,
}

local STATE_NAMES = {}
local STAGE_NAMES = {}

local function refresh_state_maps()
    if G and G.STATES and not next(STATE_NAMES) then
        for k, v in pairs(G.STATES) do
            STATE_NAMES[v] = k
        end
    end
    if G and G.STAGES and not next(STAGE_NAMES) then
        for k, v in pairs(G.STAGES) do
            STAGE_NAMES[v] = k
        end
    end
end

local function state_name(s)
    refresh_state_maps()
    return STATE_NAMES[s] or tostring(s or "UNKNOWN")
end

local function stage_name(s)
    refresh_state_maps()
    return STAGE_NAMES[s] or tostring(s or "UNKNOWN")
end

local function trim(s)
    if type(s) ~= "string" then return "" end
    return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function clean_spaces(s)
    if type(s) ~= "string" then return "" end
    return trim((s:gsub("%s+", " ")))
end

local function safe_number(v)
    if type(v) ~= "number" then return v end
    if v ~= v or v == math.huge or v == -math.huge then return nil end
    return v
end

-- Recursively collect readable text from Balatro UI node trees / DynaText objects
local function collect_ui_text(node, out)
    if type(node) ~= "table" then return end
    if node.config then
        if type(node.config.text) == "string" and node.config.text ~= "" then
            out[#out + 1] = node.config.text
        end
        local obj = node.config.object
        if type(obj) == "table" then
            if type(obj.string) == "string" then
                out[#out + 1] = obj.string
            elseif type(obj.string) == "table" then
                -- DynaText.string can be list of strings or {string=...} tables; take first active text
                local first = obj.string[1]
                if type(first) == "string" then
                    out[#out + 1] = first
                elseif type(first) == "table" and type(first.string) == "string" then
                    out[#out + 1] = first.string
                end
            elseif type(obj.strings) == "table" and obj.strings[1] and type(obj.strings[1].string) == "string" then
                out[#out + 1] = obj.strings[1].string
            end
        end
    end
    if type(node.nodes) == "table" then
        for i = 1, #node.nodes do
            collect_ui_text(node.nodes[i], out)
        end
    end
    if type(node.children) == "table" then
        for i = 1, #node.children do
            collect_ui_text(node.children[i], out)
        end
    end
end

local function extract_lines_from_ui_list(line_list)
    if type(line_list) ~= "table" then return "" end
    local lines = {}
    for i = 1, #line_list do
        local row = line_list[i]
        local parts = {}
        if type(row) == "table" then
            if row.config or row.nodes then
                collect_ui_text(row, parts)
            else
                for j = 1, #row do
                    collect_ui_text(row[j], parts)
                end
            end
        end
        local joined = clean_spaces(table.concat(parts, ""))
        if joined ~= "" then
            lines[#lines + 1] = joined
        end
    end
    return table.concat(lines, " | ")
end

-- Shadow DynaText while extracting card/tag UI descriptions so we never allocate
-- GPU love.graphics.Text objects or leak Moveable nodes into G.MOVEABLES / G.I.MOVEABLE.
local function make_dummy_dynatext(cfg)
    cfg = cfg or {}
    local str = cfg.string
    if type(str) ~= "table" then
        str = { str }
    end
    return {
        __bridge_dummy = true,
        string = str,
        config = cfg,
    }
end

local function with_dummy_dynatext(fn)
    local orig_dynatext = DynaText
    DynaText = make_dummy_dynatext
    local ok, res = pcall(fn)
    DynaText = orig_dynatext
    return ok, res
end

local function extract_card_description(card)
    if not card or type(card.generate_UIBox_ability_table) ~= "function" then
        return ""
    end
    local ok, ui_tbl = with_dummy_dynatext(function()
        return card:generate_UIBox_ability_table()
    end)
    if not ok or type(ui_tbl) ~= "table" then
        return ""
    end
    local main_text = extract_lines_from_ui_list(ui_tbl.main)
    return main_text
end

local function extract_card_name(card)
    if not card then return "Unknown" end
    if card.config and card.config.center and card.config.center.key and card.config.center.set then
        local ok, loc = pcall(localize, {
            type = "name_text",
            set = card.config.center.set,
            key = card.config.center.key,
        })
        if ok and type(loc) == "string" and loc ~= "" and loc ~= "ERROR" then
            return loc
        end
    end
    if card.ability and type(card.ability.name) == "string" then
        return card.ability.name
    end
    if card.label and type(card.label) == "string" then
        return card.label
    end
    return "Unknown"
end

local function extract_tag_info(tag_obj, tag_key, blind_type)
    local key = (tag_obj and tag_obj.key) or tag_key
    if not key or not G or not G.P_TAGS or not G.P_TAGS[key] then
        return nil, nil, nil
    end
    local name = G.P_TAGS[key].name or key
    local ok_n, loc_n = pcall(localize, { type = "name_text", set = "Tag", key = key })
    if ok_n and type(loc_n) == "string" and loc_n ~= "" and loc_n ~= "ERROR" then
        name = loc_n
    end

    local desc = ""
    if tag_obj then
        local ok_u, sprite = with_dummy_dynatext(function()
            if tag_obj.tag_sprite and tag_obj.tag_sprite.ability_UIBox_table then
                return tag_obj.tag_sprite
            end
            if type(tag_obj.get_uibox_table) == "function" then
                local dummy = {}
                return tag_obj:get_uibox_table(dummy)
            end
            return nil
        end)
        if ok_u and sprite and sprite.ability_UIBox_table then
            desc = extract_lines_from_ui_list(sprite.ability_UIBox_table.main)
        end
    end
    if desc == "" then
        local vars = {}
        local cfg = G.P_TAGS[key].config or {}
        if key == "tag_orbital" and blind_type and G.GAME and G.GAME.orbital_choices and G.GAME.round_resets then
            local ante_tbl = G.GAME.orbital_choices[G.GAME.round_resets.ante]
            local hand_key = ante_tbl and ante_tbl[blind_type]
            if hand_key then
                local ok_h, hname = pcall(localize, hand_key, "poker_hands")
                vars = { (ok_h and hname) or hand_key, cfg.levels or 3 }
            end
        elseif cfg.dollars then
            vars = { cfg.dollars }
        elseif cfg.dollars_per_hand then
            vars = { cfg.dollars_per_hand, cfg.dollars_per_hand * ((G.GAME and G.GAME.hands_played) or 0) }
        elseif cfg.dollars_per_discard then
            vars = { cfg.dollars_per_discard, cfg.dollars_per_discard * ((G.GAME and G.GAME.unused_discards) or 0) }
        elseif cfg.h_size then
            vars = { cfg.h_size }
        elseif cfg.spawn_jokers then
            vars = { cfg.spawn_jokers }
        elseif cfg.skip_bonus then
            vars = { cfg.skip_bonus, cfg.skip_bonus * (((G.GAME and G.GAME.skips) or 0) + 1) }
        elseif cfg.max then
            vars = { cfg.max }
        end
        local ok_d, raw = pcall(localize, { type = "raw_descriptions", set = "Tag", key = key, vars = vars })
        if ok_d and type(raw) == "table" then
            desc = clean_spaces(table.concat(raw, " | "))
        end
    end
    return key, name, desc
end

local function extract_edition(card)
    if not card or not card.edition then return nil end
    if card.edition.foil then return "Foil" end
    if card.edition.holo then return "Holographic" end
    if card.edition.polychrome then return "Polychrome" end
    if card.edition.negative then return "Negative" end
    return card.edition.type
end

local function extract_enhancement(card)
    if not card or not card.config or not card.config.center then return nil end
    local set = card.config.center.set
    if set == "Enhanced" then
        return card.config.center.name or card.ability.name
    end
    return nil
end

local function get_consumable_target_bounds(card)
    if not card or not card.ability or not card.ability.consumeable then
        return 0, 0
    end
    if card.ability.name == "Aura" then
        return 1, 1
    end
    local max_h = card.ability.consumeable.max_highlighted
    if max_h and max_h > 0 then
        local min_h = card.ability.consumeable.min_highlighted or 1
        local mod_num = card.ability.consumeable.mod_num or max_h
        return min_h, mod_num
    end
    return 0, 0
end

local function serialize_playing_card(card, index)
    local face_down = (card.facing == "back")
    local forced = (card.ability and card.ability.forced_selection) and true or false
    if face_down then
        return {
            index = index,
            face_down = true,
            highlighted = card.highlighted and true or false,
            forced_selection = forced,
            debuffed = card.debuff and true or false,
            label = "?? (Face Down)",
        }
    end

    local enh = extract_enhancement(card)
    local ed = extract_edition(card)
    local seal = card.seal or nil
    local rank = card.base and card.base.value or nil
    local suit = card.base and card.base.suit or nil
    local is_stone = (card.ability and card.ability.name == "Stone Card")
    local bonus_chips = 0
    if card.ability then
        bonus_chips = (card.ability.bonus or 0) + (card.ability.perma_bonus or 0)
    end
    local nominal = (not is_stone and card.base and card.base.nominal) or 0

    local label
    if is_stone then
        label = "Stone Card"
    else
        label = tostring(rank or "?") .. " of " .. tostring(suit or "?")
    end

    return {
        index = index,
        face_down = false,
        highlighted = card.highlighted and true or false,
        forced_selection = forced,
        debuffed = card.debuff and true or false,
        rank = is_stone and "Stone" or rank,
        suit = is_stone and "None" or suit,
        id = card.base and card.base.id or nil,
        nominal = nominal,
        bonus_chips = bonus_chips,
        enhancement = enh,
        edition = ed,
        seal = seal,
        label = label,
    }
end

local function serialize_joker(card, index)
    local face_down = (card.facing == "back")
    local ok_sell, can_sell = pcall(function() return card:can_sell_card() end)
    if face_down then
        return {
            index = index,
            face_down = true,
            name = "?? (Face Down Joker)",
            description = "Face down",
            sell_cost = card.sell_cost or 0,
            eternal = card.ability and card.ability.eternal and true or false,
            perishable = card.ability and card.ability.perishable and true or false,
            rental = card.ability and card.ability.rental and true or false,
            debuffed = card.debuff and true or false,
            can_sell = ok_sell and (can_sell and true or false) or false,
        }
    end
    return {
        index = index,
        face_down = false,
        key = card.config and card.config.center_key or nil,
        name = extract_card_name(card),
        en_name = card.ability and card.ability.name or nil,
        description = extract_card_description(card),
        cost = card.cost or 0,
        sell_cost = card.sell_cost or 0,
        edition = extract_edition(card),
        eternal = card.ability and card.ability.eternal and true or false,
        perishable = card.ability and card.ability.perishable and true or false,
        perish_tally = card.ability and card.ability.perish_tally or nil,
        rental = card.ability and card.ability.rental and true or false,
        debuffed = card.debuff and true or false,
        can_sell = ok_sell and (can_sell and true or false) or false,
        blueprint_compat = card.config and card.config.center and card.config.center.blueprint_compat and true or false,
    }
end

local function serialize_consumable(card, index)
    local min_t, max_t = get_consumable_target_bounds(card)
    local ok_use, can_use = pcall(function() return card:can_use_consumeable() end)
    local ok_sell, can_sell = pcall(function() return card:can_sell_card() end)
    return {
        index = index,
        key = card.config and card.config.center_key or nil,
        set = card.ability and card.ability.set or nil,
        name = extract_card_name(card),
        en_name = card.ability and card.ability.name or nil,
        description = extract_card_description(card),
        cost = card.cost or 0,
        sell_cost = card.sell_cost or 0,
        edition = extract_edition(card),
        can_use = ok_use and (can_use and true or false) or false,
        can_sell = ok_sell and (can_sell and true or false) or false,
        min_targets = min_t,
        max_targets = max_t,
    }
end

local function serialize_shop_card(card, index, kind)
    local set = card.ability and card.ability.set or kind
    local dollars_avail = (G.GAME.dollars or 0) - (G.GAME.bankrupt_at or 0)
    local cost = card.cost or 0
    local affordable = (cost <= 0) or (cost <= dollars_avail)

    local item = {
        index = index,
        kind = kind,
        key = card.config and card.config.center_key or nil,
        set = set,
        name = extract_card_name(card),
        en_name = card.ability and card.ability.name or nil,
        description = extract_card_description(card),
        cost = cost,
        edition = extract_edition(card),
        eternal = card.ability and card.ability.eternal and true or false,
        perishable = card.ability and card.ability.perishable and true or false,
        rental = card.ability and card.ability.rental and true or false,
    }

    if set == "Default" or set == "Enhanced" then
        local pc = serialize_playing_card(card, index)
        item.name = pc.label
        item.rank = pc.rank
        item.suit = pc.suit
        item.enhancement = pc.enhancement
        item.seal = pc.seal
    end

    if kind == "card" then
        local has_space = true
        if set == "Joker" then
            has_space = (card.edition and card.edition.negative) or (#G.jokers.cards < G.jokers.config.card_limit)
        elseif card.ability and card.ability.consumeable then
            has_space = (card.edition and card.edition.negative) or (#G.consumeables.cards < G.consumeables.config.card_limit)
        end
        item.can_buy = affordable and has_space
        if card.ability and card.ability.consumeable then
            local ok_u, can_u = pcall(function() return card:can_use_consumeable() end)
            item.can_buy_and_use = affordable and ok_u and (can_u and true or false) or false
            local min_t, max_t = get_consumable_target_bounds(card)
            item.min_targets = min_t
            item.max_targets = max_t
        else
            item.can_buy_and_use = false
        end
    elseif kind == "voucher" then
        item.can_redeem = affordable
    elseif kind == "booster" then
        item.can_open = affordable
        item.pack_size = card.ability and card.ability.extra or nil
        item.pack_choices = card.config and card.config.center and card.config.center.config and card.config.center.config.choose or 1
    end

    return item
end

local function serialize_pack_card(card, index)
    local set = card.ability and card.ability.set or "Unknown"
    local min_t, max_t = get_consumable_target_bounds(card)
    local can_pick = true
    if set == "Joker" then
        can_pick = (card.edition and card.edition.negative) or (#G.jokers.cards < G.jokers.config.card_limit)
    elseif card.ability and card.ability.consumeable then
        if max_t == 0 then
            local ok_u, cu = pcall(function() return card:can_use_consumeable() end)
            can_pick = ok_u and (cu and true or false) or false
        else
            -- Needs hand card target(s); pickable if hand has enough cards
            can_pick = (G.hand ~= nil and #G.hand.cards >= min_t)
        end
    end

    local item = {
        index = index,
        key = card.config and card.config.center_key or nil,
        set = set,
        name = extract_card_name(card),
        en_name = card.ability and card.ability.name or nil,
        description = extract_card_description(card),
        edition = extract_edition(card),
        eternal = card.ability and card.ability.eternal and true or false,
        perishable = card.ability and card.ability.perishable and true or false,
        rental = card.ability and card.ability.rental and true or false,
        can_pick = can_pick,
        min_targets = min_t,
        max_targets = max_t,
    }
    if set == "Default" or set == "Enhanced" then
        local pc = serialize_playing_card(card, index)
        item.name = pc.label
        item.rank = pc.rank
        item.suit = pc.suit
        item.enhancement = pc.enhancement
        item.seal = pc.seal
        item.bonus_chips = pc.bonus_chips
    end
    return item
end

-- Recursively search a UI node tree for a node with config.button == target_button
local function find_uie_by_button(node, target_button, visited)
    if type(node) ~= "table" then return nil end
    visited = visited or {}
    if visited[node] then return nil end
    visited[node] = true

    if node.config and node.config.button == target_button then
        return node
    end
    if node.UIRoot then
        local found = find_uie_by_button(node.UIRoot, target_button, visited)
        if found then return found end
    end
    if type(node.children) == "table" then
        for _, child in pairs(node.children) do
            if type(child) == "table" then
                local found = find_uie_by_button(child, target_button, visited)
                if found then return found end
                if child.config and type(child.config.object) == "table" then
                    local f2 = find_uie_by_button(child.config.object, target_button, visited)
                    if f2 then return f2 end
                end
            end
        end
    end
    return nil
end

local function find_cash_out_button()
    if not (G and G.I and G.I.UIBOX) then return nil end
    for _, box in ipairs(G.I.UIBOX) do
        if box and type(box.get_UIE_by_ID) == "function" then
            local btn = box:get_UIE_by_ID("cash_out_button")
            if btn and btn.config and btn.config.button == "cash_out" then
                return btn
            end
        end
    end
    return nil
end

local function find_select_blind_button()
    if not (G and G.blind_select_opts and G.GAME and G.GAME.blind_on_deck) then return nil end
    local key = string.lower(G.GAME.blind_on_deck)
    local opt = G.blind_select_opts[key]
    if not opt or type(opt.get_UIE_by_ID) ~= "function" then return nil end
    local btn = opt:get_UIE_by_ID("select_blind_button")
    if btn and btn.config and btn.config.button == "select_blind" then
        return btn
    end
    return nil
end

local function find_skip_blind_button()
    if not (G and G.blind_select_opts and G.GAME and G.GAME.blind_on_deck) then return nil end
    local on_deck = G.GAME.blind_on_deck
    if on_deck ~= "Small" and on_deck ~= "Big" then return nil end
    local opt = G.blind_select_opts[string.lower(on_deck)]
    if not opt then return nil end
    local tag_container = opt:get_UIE_by_ID("tag_container")
    if not tag_container then return nil end
    return find_uie_by_button(tag_container, "skip_blind")
end

local function can_reroll_boss_now()
    if not (G and G.GAME and G.GAME.used_vouchers and G.GAME.round_resets) then return false end
    local avail = (G.GAME.dollars or 0) - (G.GAME.bankrupt_at or 0)
    if avail < 10 then return false end
    if G.GAME.used_vouchers["v_retcon"] then return true end
    if G.GAME.used_vouchers["v_directors_cut"] and not G.GAME.round_resets.boss_rerolled then return true end
    return false
end

local function detect_overlay()
    if not (G and G.OVERLAY_MENU) then return "NONE" end
    if type(G.OVERLAY_MENU.get_UIE_by_ID) == "function" then
        if G.OVERLAY_MENU:get_UIE_by_ID("you_win_UI") then
            return "WIN"
        end
        if G.OVERLAY_MENU:get_UIE_by_ID("from_game_over") then
            return "GAME_OVER"
        end
    end
    if G.STATE == G.STATES.GAME_OVER then
        return "GAME_OVER"
    end
    return "OTHER"
end

local function blocking_queue_count()
    if not (G and G.E_MANAGER and G.E_MANAGER.queues and G.E_MANAGER.queues.base) then
        return 0
    end
    local count = 0
    local q = G.E_MANAGER.queues.base
    for i = 1, #q do
        local ev = q[i]
        if ev and ev.blocking ~= false and not ev.complete then
            count = count + 1
        end
    end
    return count
end

local function is_pack_state(s)
    return s == G.STATES.TAROT_PACK
        or s == G.STATES.PLANET_PACK
        or s == G.STATES.SPECTRAL_PACK
        or s == G.STATES.STANDARD_PACK
        or s == G.STATES.BUFFOON_PACK
end

local function check_readiness()
    if not G or not G.STATES then
        return false, "game_not_initialized"
    end
    if G.screenwipe then
        return false, "screenwipe"
    end

    local overlay = detect_overlay()
    if overlay == "WIN" then
        return true, nil
    end
    if G.STATE == G.STATES.GAME_OVER then
        if G.OVERLAY_MENU then
            return true, nil
        end
        return false, "waiting_game_over_ui"
    end
    if overlay == "OTHER" then
        return true, nil
    end

    if G.CONTROLLER and G.CONTROLLER.locked then
        return false, "controller_locked"
    end
    local qn = blocking_queue_count()
    if qn > 0 then
        return false, "events_queued:" .. tostring(qn)
    end

    local st = G.STATE
    if st == G.STATES.SPLASH then
        return false, "splash"
    elseif st == G.STATES.MENU then
        if G.MAIN_MENU_UI then return true, nil end
        return false, "menu_loading"
    elseif st == G.STATES.BLIND_SELECT then
        if G.STATE_COMPLETE and G.blind_select and G.blind_select_opts and find_select_blind_button() then
            return true, nil
        end
        return false, "blind_select_loading"
    elseif st == G.STATES.SELECTING_HAND then
        if G.STATE_COMPLETE and G.hand and G.hand.cards then
            if #G.hand.cards > 0 or (G.hand.config and G.hand.config.card_limit <= 0) then
                return true, nil
            end
        end
        return false, "hand_loading"
    elseif st == G.STATES.ROUND_EVAL then
        if G.round_eval and find_cash_out_button() then
            return true, nil
        end
        return false, "round_eval_tallying"
    elseif st == G.STATES.SHOP then
        if G.STATE_COMPLETE and G.shop and G.shop_jokers and G.shop_vouchers and G.shop_booster then
            return true, nil
        end
        return false, "shop_loading"
    elseif is_pack_state(st) then
        if not (G.booster_pack and G.pack_cards and G.pack_cards.cards and #G.pack_cards.cards > 0) then
            return false, "pack_loading"
        end
        if st == G.STATES.TAROT_PACK or st == G.STATES.SPECTRAL_PACK then
            if not (G.hand and G.hand.cards and (#G.hand.cards > 0 or (G.hand.config and G.hand.config.card_limit <= 0))) then
                return false, "pack_hand_loading"
            end
        end
        return true, nil
    else
        return false, "transient_state:" .. state_name(st)
    end
end

-- Fair deck summary (matches Balatro's Deck Preview modal - NEVER exposes draw order!)
local function build_deck_summary()
    if not (G and G.deck and G.deck.cards) then return nil end
    local by_suit = { Spades = 0, Hearts = 0, Clubs = 0, Diamonds = 0, Stone = 0 }
    local by_rank = {}
    local enhanced = 0
    local sealed = 0
    local editioned = 0

    for i = 1, #G.deck.cards do
        local c = G.deck.cards[i]
        local is_stone = (c.ability and c.ability.name == "Stone Card")
        if is_stone then
            by_suit.Stone = by_suit.Stone + 1
            by_rank.Stone = (by_rank.Stone or 0) + 1
        elseif c.base then
            if c.base.suit then
                by_suit[c.base.suit] = (by_suit[c.base.suit] or 0) + 1
            end
            if c.base.value then
                by_rank[c.base.value] = (by_rank[c.base.value] or 0) + 1
            end
        end
        if extract_enhancement(c) then enhanced = enhanced + 1 end
        if c.seal then sealed = sealed + 1 end
        if extract_edition(c) then editioned = editioned + 1 end
    end

    return {
        remaining = #G.deck.cards,
        total = (G.playing_cards and #G.playing_cards) or #G.deck.cards,
        by_suit = by_suit,
        by_rank = by_rank,
        enhanced_count = enhanced,
        sealed_count = sealed,
        edition_count = editioned,
    }
end

local function build_available_decks()
    local decks = json.array({})
    if not (G and G.P_CENTER_POOLS and G.P_CENTER_POOLS.Back) then return decks end
    for _, back in ipairs(G.P_CENTER_POOLS.Back) do
        if not back.omit then
            local loc_name = back.name
            local ok_n, ln = pcall(localize, { type = "name_text", set = "Back", key = back.key })
            if ok_n and type(ln) == "string" and ln ~= "" and ln ~= "ERROR" then
                loc_name = ln
            end
            decks[#decks + 1] = {
                key = back.key,
                name = loc_name,
                en_name = back.name,
                unlocked = back.unlocked and true or false,
                order = back.order,
            }
        end
    end
    return decks
end

local function has_save_file()
    if G and G.SAVED_GAME then return true end
    if not (G and G.SETTINGS and G.SETTINGS.profile and love and love.filesystem) then
        return false
    end
    return love.filesystem.getInfo(G.SETTINGS.profile .. "/save.jkr") ~= nil
end

local function load_saved_game()
    if G and G.SAVED_GAME then return G.SAVED_GAME end
    if not (G and G.SETTINGS and G.SETTINGS.profile and type(get_compressed) == "function" and type(STR_UNPACK) == "function") then
        return nil
    end
    local raw = get_compressed(G.SETTINGS.profile .. "/save.jkr")
    if not raw then return nil end
    local ok, unpacked = pcall(STR_UNPACK, raw)
    if ok and type(unpacked) == "table" then
        G.SAVED_GAME = unpacked
        return unpacked
    end
    return nil
end

local function build_legal_actions(overlay, ready)
    local actions = json.array({})
    if not ready then return actions end

    local st = G.STATE
    if overlay == "WIN" then
        actions[#actions + 1] = "continue_endless"
        actions[#actions + 1] = "start_run"
        actions[#actions + 1] = "go_to_menu"
        return actions
    end
    if overlay == "GAME_OVER" or st == G.STATES.GAME_OVER then
        actions[#actions + 1] = "start_run"
        actions[#actions + 1] = "go_to_menu"
        return actions
    end
    if overlay == "OTHER" then
        actions[#actions + 1] = "dismiss_overlay"
        return actions
    end

    if st == G.STATES.MENU then
        actions[#actions + 1] = "start_run"
        if has_save_file() then actions[#actions + 1] = "continue_run" end
    elseif st == G.STATES.BLIND_SELECT then
        actions[#actions + 1] = "select_blind"
        if find_skip_blind_button() then actions[#actions + 1] = "skip_blind" end
        if can_reroll_boss_now() then actions[#actions + 1] = "reroll_boss" end
        if G.jokers and #G.jokers.cards > 0 then actions[#actions + 1] = "sell"; actions[#actions + 1] = "reorder" end
        if G.consumeables and #G.consumeables.cards > 0 then actions[#actions + 1] = "use_consumable" end
    elseif st == G.STATES.SELECTING_HAND then
        actions[#actions + 1] = "play"
        actions[#actions + 1] = "preview_hand"
        if G.GAME and G.GAME.current_round and (G.GAME.current_round.discards_left or 0) > 0 then
            actions[#actions + 1] = "discard"
        end
        actions[#actions + 1] = "sort_hand"
        actions[#actions + 1] = "reorder"
        if G.consumeables and #G.consumeables.cards > 0 then actions[#actions + 1] = "use_consumable" end
        if (G.jokers and #G.jokers.cards > 0) or (G.consumeables and #G.consumeables.cards > 0) then
            actions[#actions + 1] = "sell"
        end
    elseif st == G.STATES.ROUND_EVAL then
        actions[#actions + 1] = "cash_out"
    elseif st == G.STATES.SHOP then
        if G.shop_jokers and #G.shop_jokers.cards > 0 then actions[#actions + 1] = "shop_buy" end
        if G.shop_vouchers and #G.shop_vouchers.cards > 0 then actions[#actions + 1] = "shop_redeem" end
        if G.shop_booster and #G.shop_booster.cards > 0 then actions[#actions + 1] = "shop_open_pack" end
        actions[#actions + 1] = "shop_reroll"
        actions[#actions + 1] = "shop_next"
        if G.jokers and #G.jokers.cards > 0 then actions[#actions + 1] = "reorder"; actions[#actions + 1] = "sell" end
        if G.consumeables and #G.consumeables.cards > 0 then actions[#actions + 1] = "use_consumable" end
    elseif is_pack_state(st) then
        actions[#actions + 1] = "pack_pick"
        actions[#actions + 1] = "pack_skip"
        if G.hand and #G.hand.cards > 0 then actions[#actions + 1] = "reorder" end
        if G.jokers and #G.jokers.cards > 0 then actions[#actions + 1] = "sell" end
        if G.consumeables and #G.consumeables.cards > 0 then actions[#actions + 1] = "use_consumable" end
    end
    return actions
end

local function build_state()
    refresh_state_maps()
    local overlay = detect_overlay()
    local ready, busy_reason = check_readiness()
    local st = G and G.STATE
    local st_name = state_name(st)

    local res = {
        bridge_version = Bridge.version,
        state = st_name,
        stage = stage_name(G and G.STAGE),
        overlay = overlay,
        ready = ready,
        busy_reason = busy_reason,
        paused = (G and G.SETTINGS and G.SETTINGS.paused) and true or false,
        gamespeed = (G and G.SETTINGS and G.SETTINGS.GAMESPEED) or 1,
        language = (G and G.SETTINGS and G.SETTINGS.language) or "en-us",
        legal_actions = build_legal_actions(overlay, ready),
    }

    if st == G.STATES.MENU or st == G.STATES.GAME_OVER or overlay == "WIN" then
        res.has_saved_run = has_save_file()
        res.available_decks = build_available_decks()
    end

    if G and G.STAGE == G.STAGES.RUN and G.GAME and G.GAME.round_resets and G.GAME.current_round then
        local g = G.GAME
        local cr = g.current_round
        local rr = g.round_resets
        local rs = g.round_scores or {}
        local best_hand = (rs.hand and safe_number(rs.hand.amt)) or 0
        local deck_key = g.selected_back_key and g.selected_back_key.key or (g.selected_back and g.selected_back.effect and g.selected_back.effect.center and g.selected_back.effect.center.key)
        local deck_name = g.selected_back and g.selected_back.name or "Unknown"
        if deck_key then
            local ok_dn, dn = pcall(localize, { type = "name_text", set = "Back", key = deck_key })
            if ok_dn and type(dn) == "string" and dn ~= "" and dn ~= "ERROR" then
                deck_name = dn
            end
        end

        res.run = {
            seed = g.pseudorandom and g.pseudorandom.seed or nil,
            seeded = g.seeded and true or false,
            deck = deck_name,
            deck_key = deck_key,
            stake = g.stake or 1,
            ante = rr.ante or 1,
            win_ante = g.win_ante or 8,
            round = g.round or 0,
            won = g.won and true or false,
            endless = ((rr.ante or 1) > (g.win_ante or 8)) or (g.won and overlay ~= "WIN") and true or false,
            dollars = g.dollars or 0,
            bankrupt_at = g.bankrupt_at or 0,
            hands_left = cr.hands_left or 0,
            discards_left = cr.discards_left or 0,
            base_hands = rr.hands or 0,
            base_discards = rr.discards or 0,
            hand_size = (G.hand and G.hand.config and (G.hand.config.real_card_limit or G.hand.config.card_limit)) or 0,
            joker_count = (G.jokers and G.jokers.cards) and #G.jokers.cards or 0,
            joker_slots = (G.jokers and G.jokers.config and G.jokers.config.card_limit) or 0,
            consumable_count = (G.consumeables and G.consumeables.cards) and #G.consumeables.cards or 0,
            consumable_slots = (G.consumeables and G.consumeables.config and G.consumeables.config.card_limit) or 0,
            chips = safe_number(g.chips) or 0,
            best_hand = best_hand,
            hands_played = g.hands_played or 0,
            cards_played = (rs.cards_played and rs.cards_played.amt) or 0,
            cards_discarded = (rs.cards_discarded and rs.cards_discarded.amt) or 0,
            cards_purchased = (rs.cards_purchased and rs.cards_purchased.amt) or 0,
            times_rerolled = (rs.times_rerolled and rs.times_rerolled.amt) or 0,
            skips = g.skips or 0,
            most_played_hand = cr.most_played_poker_hand or nil,
        }

        -- Active blind
        if g.blind and g.blind.name and g.blind.name ~= "" then
            local ok_dt, debuff_txt = pcall(function() return g.blind:get_loc_debuff_text() end)
            local ok_bt, btype = pcall(function() return g.blind:get_type() end)
            local bname = g.blind.loc_name or g.blind.name
            res.blind = {
                name = bname,
                en_name = g.blind.name,
                key = g.blind.config and g.blind.config.blind and g.blind.config.blind.key or nil,
                type = (ok_bt and btype) or nil,
                chips_required = safe_number(g.blind.chips) or 0,
                reward = g.blind.dollars or 0,
                boss = g.blind.boss and true or false,
                disabled = g.blind.disabled and true or false,
                triggered = g.blind.triggered and true or false,
                debuff_text = (ok_dt and type(debuff_txt) == "string") and clean_spaces(debuff_txt) or "",
            }
        end

        -- Jokers
        local jokers = json.array({})
        if G.jokers and G.jokers.cards then
            for i = 1, #G.jokers.cards do
                jokers[i] = serialize_joker(G.jokers.cards[i], i)
            end
        end
        res.jokers = jokers

        -- Consumables
        local consumables = json.array({})
        if G.consumeables and G.consumeables.cards then
            for i = 1, #G.consumeables.cards do
                consumables[i] = serialize_consumable(G.consumeables.cards[i], i)
            end
        end
        res.consumables = consumables

        -- Hand cards (only when hand is visibly shown: playing a blind or Arcana/Spectral/Planet pack)
        if G.hand and G.hand.cards and (st == G.STATES.SELECTING_HAND or st == G.STATES.TAROT_PACK or st == G.STATES.SPECTRAL_PACK or st == G.STATES.PLANET_PACK) then
            local hand = json.array({})
            for i = 1, #G.hand.cards do
                hand[i] = serialize_playing_card(G.hand.cards[i], i)
            end
            res.hand = hand
        end

        -- Blind Select options
        if st == G.STATES.BLIND_SELECT and rr.blind_choices and rr.blind_states then
            local blinds = json.array({})
            local blind_ante = rr.blind_ante or rr.ante or 1
            local ante_scaling = (g.starting_params and g.starting_params.ante_scaling) or 1
            for _, btype in ipairs({ "Small", "Big", "Boss" }) do
                local bkey = rr.blind_choices[btype]
                local bcfg = bkey and G.P_BLINDS and G.P_BLINDS[bkey]
                if bcfg then
                    local ok_bn, bname = pcall(localize, { type = "name_text", key = bcfg.key, set = "Blind" })
                    local ok_bd, bdesc_tbl = pcall(localize, {
                        type = "raw_descriptions",
                        key = bcfg.key,
                        set = "Blind",
                        vars = { localize(cr.most_played_poker_hand or "High Card", "poker_hands") },
                    })
                    local bdesc = (ok_bd and type(bdesc_tbl) == "table") and clean_spaces(table.concat(bdesc_tbl, " | ")) or ""
                    local req_chips = get_blind_amount(blind_ante) * (bcfg.mult or 1) * ante_scaling
                    local no_rew = g.modifiers and g.modifiers.no_blind_reward and g.modifiers.no_blind_reward[btype]
                    local reward = no_rew and 0 or (bcfg.dollars or 0)

                    local tag_key, tag_name, tag_desc = nil, nil, nil
                    if btype == "Small" or btype == "Big" then
                        local tag_obj = nil
                        if G.blind_select_opts and G.blind_select_opts[string.lower(btype)] then
                            local tc = G.blind_select_opts[string.lower(btype)]:get_UIE_by_ID("tag_container")
                            if tc and tc.config and tc.config.ref_table then
                                tag_obj = tc.config.ref_table
                            end
                        end
                        local raw_tag_key = rr.blind_tags and rr.blind_tags[btype]
                        tag_key, tag_name, tag_desc = extract_tag_info(tag_obj, raw_tag_key, btype)
                    end

                    blinds[#blinds + 1] = {
                        type = btype,
                        status = rr.blind_states[btype] or "Upcoming",
                        key = bcfg.key,
                        name = (ok_bn and type(bname) == "string" and bname ~= "ERROR") and bname or bcfg.name,
                        chips_required = safe_number(req_chips) or 0,
                        reward = reward,
                        debuff_text = bdesc,
                        tag_key = tag_key,
                        tag_name = tag_name,
                        tag_desc = tag_desc,
                    }
                end
            end
            res.blind_select = {
                on_deck = g.blind_on_deck or "Small",
                can_skip = find_skip_blind_button() ~= nil,
                can_reroll_boss = can_reroll_boss_now(),
                boss_reroll_cost = 10,
                blinds = blinds,
            }
        end

        -- Round Eval
        if st == G.STATES.ROUND_EVAL then
            res.round_eval = {
                cash_out_ready = find_cash_out_button() ~= nil,
                cash_out_dollars = cr.dollars or 0,
            }
        end

        -- Shop
        if st == G.STATES.SHOP then
            local s_cards = json.array({})
            if G.shop_jokers and G.shop_jokers.cards then
                for i = 1, #G.shop_jokers.cards do
                    s_cards[i] = serialize_shop_card(G.shop_jokers.cards[i], i, "card")
                end
            end
            local s_vouchers = json.array({})
            if G.shop_vouchers and G.shop_vouchers.cards then
                for i = 1, #G.shop_vouchers.cards do
                    s_vouchers[i] = serialize_shop_card(G.shop_vouchers.cards[i], i, "voucher")
                end
            end
            local s_boosters = json.array({})
            if G.shop_booster and G.shop_booster.cards then
                for i = 1, #G.shop_booster.cards do
                    s_boosters[i] = serialize_shop_card(G.shop_booster.cards[i], i, "booster")
                end
            end
            local rcost = cr.reroll_cost or 0
            local can_reroll = (rcost == 0) or (((g.dollars or 0) - (g.bankrupt_at or 0) - rcost) >= 0)
            res.shop = {
                reroll_cost = rcost,
                free_rerolls = cr.free_rerolls or 0,
                can_reroll = can_reroll,
                cards = s_cards,
                vouchers = s_vouchers,
                boosters = s_boosters,
            }
        end

        -- Booster Pack
        if is_pack_state(st) then
            local p_cards = json.array({})
            if G.pack_cards and G.pack_cards.cards then
                for i = 1, #G.pack_cards.cards do
                    p_cards[i] = serialize_pack_card(G.pack_cards.cards[i], i)
                end
            end
            res.pack = {
                type = st_name,
                choices_left = g.pack_choices or 1,
                can_skip = #p_cards > 0,
                cards = p_cards,
            }
        end

        -- Poker hands
        if G.handlist and g.hands then
            local ph = json.array({})
            for i = 1, #G.handlist do
                local hkey = G.handlist[i]
                local hd = g.hands[hkey]
                if hd and hd.visible then
                    local ok_hn, hloc = pcall(localize, hkey, "poker_hands")
                    ph[#ph + 1] = {
                        key = hkey,
                        name = (ok_hn and type(hloc) == "string" and hloc ~= "ERROR") and hloc or hkey,
                        level = hd.level or 1,
                        chips = safe_number(hd.chips) or 0,
                        mult = safe_number(hd.mult) or 0,
                        played = hd.played or 0,
                    }
                end
            end
            res.poker_hands = ph
        end

        -- Active Tags
        local tags = json.array({})
        if g.tags then
            for i = 1, #g.tags do
                local tkey, tname, tdesc = extract_tag_info(g.tags[i], g.tags[i].key, nil)
                tags[#tags + 1] = {
                    key = tkey,
                    name = tname,
                    description = tdesc,
                }
            end
        end
        res.tags = tags

        -- Redeemed Vouchers
        local vouchers = json.array({})
        if g.used_vouchers then
            for vkey, used in pairs(g.used_vouchers) do
                if used then
                    local ok_vn, vname = pcall(localize, { type = "name_text", set = "Voucher", key = vkey })
                    vouchers[#vouchers + 1] = {
                        key = vkey,
                        name = (ok_vn and type(vname) == "string" and vname ~= "ERROR") and vname or vkey,
                    }
                end
            end
        end
        res.vouchers_used = vouchers

        -- Fair Deck Summary (composition only, NEVER card order)
        res.deck_summary = build_deck_summary()
    end

    return res
end

-- Helper: highlight exact 1-based indices in G.hand (respecting forced_selection)
local function select_hand_indices(indices, allow_empty)
    if not (G and G.hand and G.hand.cards) then
        return nil, "G.hand is not available"
    end
    if type(indices) ~= "table" then
        return nil, "indices must be a list of 1-based card positions"
    end
    if not allow_empty and #indices == 0 then
        return nil, "must specify at least 1 card index"
    end
    if #indices > 5 then
        return nil, "cannot select more than 5 cards"
    end

    local seen = {}
    local cards = {}
    local n = #G.hand.cards
    for i = 1, #indices do
        local idx = tonumber(indices[i])
        if not idx or math.floor(idx) ~= idx or idx < 1 or idx > n then
            return nil, string.format("invalid hand card index %s (valid: 1..%d)", tostring(indices[i]), n)
        end
        if seen[idx] then
            return nil, string.format("duplicate hand card index %d", idx)
        end
        seen[idx] = true
        cards[#cards + 1] = G.hand.cards[idx]
    end

    -- Check forced_selection (e.g., Cerulean Bell boss blind)
    for i = 1, n do
        local c = G.hand.cards[i]
        if c.ability and c.ability.forced_selection and not seen[i] then
            return nil, string.format("card #%d is forced-selected by Boss Blind and must be included", i)
        end
    end

    G.hand:unhighlight_all()
    for i = 1, #cards do
        local c = cards[i]
        if not c.highlighted then
            G.hand:add_to_highlighted(c, true)
        end
    end
    return cards, nil
end

local function resolve_deck_center(deck_arg)
    if not deck_arg or deck_arg == "" then
        return G.P_CENTERS["b_red"], "b_red"
    end
    local target = tostring(deck_arg)
    local lower = string.lower(target)
    if G.P_CENTERS[target] and G.P_CENTERS[target].set == "Back" then
        return G.P_CENTERS[target], target
    end
    if G.P_CENTERS["b_" .. lower] and G.P_CENTERS["b_" .. lower].set == "Back" then
        return G.P_CENTERS["b_" .. lower], "b_" .. lower
    end
    for k, v in pairs(G.P_CENTERS) do
        if v.set == "Back" and not v.omit then
            if string.lower(v.name or "") == lower or string.lower(k) == lower then
                return v, k
            end
        end
    end
    return nil, nil
end

local function note_action(label)
    Bridge.last_action = label
    Bridge.last_action_timer = 3.0
end

local HANDLERS = {}

function HANDLERS.ping()
    return {
        pong = true,
        bridge_version = Bridge.version,
        game_version = VERSION or "unknown",
        port = Bridge.port,
        moveables = (G and G.MOVEABLES) and #G.MOVEABLES or 0,
        i_moveable = (G and G.I and G.I.MOVEABLE) and #G.I.MOVEABLE or 0,
        lua_mem_kb = math.floor(collectgarbage("count")),
        fps = (love and love.timer and love.timer.getFPS) and love.timer.getFPS() or nil,
    }
end

function HANDLERS.poll()
    refresh_state_maps()
    local overlay = detect_overlay()
    local ready, busy_reason = check_readiness()
    return {
        bridge_version = Bridge.version,
        state = state_name(G and G.STATE),
        stage = stage_name(G and G.STAGE),
        overlay = overlay,
        ready = ready,
        busy_reason = busy_reason,
        paused = (G and G.SETTINGS and G.SETTINGS.paused) and true or false,
        gamespeed = (G and G.SETTINGS and G.SETTINGS.GAMESPEED) or 1,
    }
end

function HANDLERS.state()
    return build_state()
end

function HANDLERS.set_speed(params)
    local speed = tonumber(params and params.speed)
    if not speed or speed < 0.5 or speed > 16 then
        error("speed must be a number between 0.5 and 16")
    end
    G.SETTINGS.GAMESPEED = speed
    note_action("speed -> " .. tostring(speed) .. "x")
    return { gamespeed = G.SETTINGS.GAMESPEED }
end

function HANDLERS.start_run(params)
    params = params or {}
    local center, deck_key = resolve_deck_center(params.deck)
    if not center then
        error("unknown deck: " .. tostring(params.deck))
    end
    if not center.unlocked then
        error("deck is locked on this profile: " .. tostring(deck_key))
    end

    local stake = tonumber(params.stake or 1)
    if not stake or math.floor(stake) ~= stake or stake < 1 or stake > 8 then
        error("stake must be an integer between 1 and 8")
    end

    local seed = nil
    if params.seed and tostring(params.seed) ~= "" then
        seed = string.upper(tostring(params.seed))
    end

    if G.OVERLAY_MENU then
        G.FUNCS.exit_overlay_menu()
    end
    G.GAME = G.GAME or {}
    G.GAME.viewed_back = Back(center)
    G.GAME.selected_back = Back(center)

    G.FUNCS.start_run(nil, {
        stake = stake,
        seed = seed,
    })
    note_action("start_run " .. deck_key .. (seed and (" seed=" .. seed) or ""))
    return { dispatched = true, deck = deck_key, stake = stake, seed = seed }
end

function HANDLERS.continue_run()
    if G.STATE ~= G.STATES.MENU then
        error("continue_run is only valid in MENU state (current: " .. state_name(G.STATE) .. ")")
    end
    local saved = load_saved_game()
    if not saved then
        error("no saved run available to continue")
    end
    if G.OVERLAY_MENU then
        G.FUNCS.exit_overlay_menu()
    end
    G.FUNCS.start_run(nil, { savetext = saved })
    note_action("continue_run")
    return { dispatched = true }
end

function HANDLERS.go_to_menu()
    if G.OVERLAY_MENU then
        G.FUNCS.exit_overlay_menu()
    end
    G.FUNCS.go_to_menu({})
    note_action("go_to_menu")
    return { dispatched = true }
end

function HANDLERS.dismiss_overlay()
    if not G.OVERLAY_MENU then
        error("no overlay menu is currently open")
    end
    if type(G.FUNCS.continue_unlock) == "function" then
        G.FUNCS.continue_unlock()
    else
        G.FUNCS.exit_overlay_menu()
    end
    note_action("dismiss_overlay")
    return { dispatched = true }
end

function HANDLERS.continue_endless()
    if detect_overlay() ~= "WIN" then
        error("not currently on the You Win screen")
    end
    G.FUNCS.exit_overlay_menu()
    note_action("continue_endless")
    return { dispatched = true }
end

function HANDLERS.select_blind()
    local ready, reason = check_readiness()
    if G.STATE ~= G.STATES.BLIND_SELECT then
        error("select_blind requires BLIND_SELECT state (current: " .. state_name(G.STATE) .. ")")
    end
    if not ready then
        error("game is not ready: " .. tostring(reason))
    end
    local btn = find_select_blind_button()
    if not btn then
        error("select_blind_button not found")
    end
    G.FUNCS.select_blind(btn)
    note_action("select_blind (" .. tostring(G.GAME.blind_on_deck) .. ")")
    return { dispatched = true, blind = G.GAME.blind_on_deck }
end

function HANDLERS.skip_blind()
    local ready, reason = check_readiness()
    if G.STATE ~= G.STATES.BLIND_SELECT then
        error("skip_blind requires BLIND_SELECT state (current: " .. state_name(G.STATE) .. ")")
    end
    if not ready then
        error("game is not ready: " .. tostring(reason))
    end
    local btn = find_skip_blind_button()
    if not btn then
        error("cannot skip current blind (" .. tostring(G.GAME.blind_on_deck) .. ")")
    end
    local skipped = G.GAME.blind_on_deck
    G.FUNCS.skip_blind(btn)
    note_action("skip_blind (" .. tostring(skipped) .. ")")
    return { dispatched = true, skipped = skipped }
end

function HANDLERS.reroll_boss()
    local ready, reason = check_readiness()
    if G.STATE ~= G.STATES.BLIND_SELECT then
        error("reroll_boss requires BLIND_SELECT state (current: " .. state_name(G.STATE) .. ")")
    end
    if not ready then
        error("game is not ready: " .. tostring(reason))
    end
    if not can_reroll_boss_now() then
        error("cannot reroll boss blind (requires Director's Cut / Retcon voucher and >= $10)")
    end
    G.FUNCS.reroll_boss({})
    note_action("reroll_boss")
    return { dispatched = true }
end

function HANDLERS.preview_hand(params)
    if G.STATE ~= G.STATES.SELECTING_HAND then
        error("preview_hand requires SELECTING_HAND state")
    end
    local indices = params and params.indices
    if type(indices) ~= "table" or #indices == 0 or #indices > 5 then
        error("preview_hand requires 1..5 card indices")
    end
    local cards = {}
    local seen = {}
    local has_face_down = false
    for i = 1, #indices do
        local idx = tonumber(indices[i])
        if not idx or math.floor(idx) ~= idx or idx < 1 or idx > #G.hand.cards then
            error("invalid card index: " .. tostring(indices[i]))
        end
        if seen[idx] then error("duplicate card index: " .. tostring(idx)) end
        seen[idx] = true
        local c = G.hand.cards[idx]
        if c.facing == "back" then has_face_down = true end
        cards[#cards + 1] = c
    end

    -- Respect Balatro's exact face-down rule: do not leak hand type if any selected card is face-down!
    local text, disp_text, poker_hands = G.FUNCS.get_poker_hand_info(cards)
    local boss_debuffed = false
    if text ~= "NULL" and G.GAME and G.GAME.blind then
        boss_debuffed = G.GAME.blind:debuff_hand(cards, poker_hands, text, true) and true or false
    end
    if has_face_down then
        return {
            face_down = true,
            hand_name = "????",
            disp_name = "????",
            level = nil,
            chips = nil,
            mult = nil,
            boss_debuffed = boss_debuffed,
        }
    end
    local hd = G.GAME.hands[text]
    return {
        face_down = false,
        hand_name = text,
        disp_name = disp_text,
        level = hd and hd.level or 0,
        chips = hd and safe_number(hd.chips) or 0,
        mult = hd and safe_number(hd.mult) or 0,
        boss_debuffed = boss_debuffed,
    }
end

function HANDLERS.play(params)
    local ready, reason = check_readiness()
    if G.STATE ~= G.STATES.SELECTING_HAND then
        error("play requires SELECTING_HAND state (current: " .. state_name(G.STATE) .. ")")
    end
    if not ready then
        error("game is not ready: " .. tostring(reason))
    end
    if G.GAME.blind and G.GAME.blind.block_play then
        error("play is currently blocked by blind")
    end
    local cards, err = select_hand_indices(params and params.indices, false)
    if err then error(err) end
    if #G.hand.highlighted <= 0 or #G.hand.highlighted > 5 then
        error("invalid highlighted card count: " .. tostring(#G.hand.highlighted))
    end
    G.FUNCS.play_cards_from_highlighted({})
    note_action("play " .. #cards .. " card(s)")
    return { dispatched = true, count = #cards }
end

function HANDLERS.discard(params)
    local ready, reason = check_readiness()
    if G.STATE ~= G.STATES.SELECTING_HAND then
        error("discard requires SELECTING_HAND state (current: " .. state_name(G.STATE) .. ")")
    end
    if not ready then
        error("game is not ready: " .. tostring(reason))
    end
    if (G.GAME.current_round.discards_left or 0) <= 0 then
        error("no discards remaining")
    end
    local cards, err = select_hand_indices(params and params.indices, false)
    if err then error(err) end
    G.FUNCS.discard_cards_from_highlighted({})
    note_action("discard " .. #cards .. " card(s)")
    return { dispatched = true, count = #cards }
end

function HANDLERS.sort_hand(params)
    if not (G and G.hand and G.hand.cards) then
        error("G.hand is not available")
    end
    local by = string.lower(tostring((params and params.by) or "rank"))
    if by == "rank" or by == "value" then
        G.FUNCS.sort_hand_value({})
    elseif by == "suit" then
        G.FUNCS.sort_hand_suit({})
    else
        error("sort_hand 'by' must be 'rank' or 'suit'")
    end
    G.hand:set_ranks()
    G.hand:align_cards()
    note_action("sort_hand " .. by)
    return { dispatched = true, by = by }
end

function HANDLERS.reorder(params)
    local ready, reason = check_readiness()
    if not ready then
        error("game is not ready: " .. tostring(reason))
    end
    local area_name = string.lower(tostring((params and params.area) or ""))
    local area = nil
    if area_name == "jokers" or area_name == "joker" then
        area = G.jokers
    elseif area_name == "hand" then
        area = G.hand
    elseif area_name == "consumables" or area_name == "consumable" then
        area = G.consumeables
    else
        error("reorder area must be 'jokers', 'hand', or 'consumables'")
    end
    if not (area and area.cards and #area.cards > 1) then
        error("area '" .. area_name .. "' has fewer than 2 cards")
    end

    local n = #area.cards
    if params.order then
        if type(params.order) ~= "table" or #params.order ~= n then
            error(string.format("order must be a permutation of 1..%d", n))
        end
        local seen = {}
        local new_cards = {}
        for i = 1, n do
            local idx = tonumber(params.order[i])
            if not idx or math.floor(idx) ~= idx or idx < 1 or idx > n or seen[idx] then
                error(string.format("order must be a valid permutation of 1..%d", n))
            end
            seen[idx] = true
            new_cards[i] = area.cards[idx]
        end
        area.cards = new_cards
    else
        local from_i = tonumber(params.from)
        local to_i = tonumber(params.to)
        if not from_i or not to_i or math.floor(from_i) ~= from_i or math.floor(to_i) ~= to_i
            or from_i < 1 or from_i > n or to_i < 1 or to_i > n then
            error(string.format("from/to must be integers in 1..%d", n))
        end
        local card = table.remove(area.cards, from_i)
        table.insert(area.cards, to_i, card)
    end

    area:set_ranks()
    area:align_cards()
    if type(play_sound) == "function" then pcall(play_sound, "cardSlide1") end
    note_action("reorder " .. area_name)
    return { dispatched = true, area = area_name }
end

function HANDLERS.cash_out()
    local ready, reason = check_readiness()
    if G.STATE ~= G.STATES.ROUND_EVAL then
        error("cash_out requires ROUND_EVAL state (current: " .. state_name(G.STATE) .. ")")
    end
    if not ready then
        error("game is not ready: " .. tostring(reason))
    end
    local btn = find_cash_out_button()
    if not btn then
        error("cash_out button is not ready yet")
    end
    local dollars = G.GAME.current_round.dollars or 0
    G.FUNCS.cash_out(btn)
    note_action("cash_out +$" .. tostring(dollars))
    return { dispatched = true, dollars = dollars }
end

function HANDLERS.shop_buy(params)
    local ready, reason = check_readiness()
    if G.STATE ~= G.STATES.SHOP then
        error("shop_buy requires SHOP state (current: " .. state_name(G.STATE) .. ")")
    end
    if not ready then error("game is not ready: " .. tostring(reason)) end
    local idx = tonumber(params and params.index)
    local buy_and_use = (params and params.use) and true or false
    if not (G.shop_jokers and G.shop_jokers.cards) then error("shop card area unavailable") end
    if not idx or math.floor(idx) ~= idx or idx < 1 or idx > #G.shop_jokers.cards then
        error(string.format("invalid shop card index %s (valid: 1..%d)", tostring(idx), #G.shop_jokers.cards))
    end

    local card = G.shop_jokers.cards[idx]
    local avail = (G.GAME.dollars or 0) - (G.GAME.bankrupt_at or 0)
    if (card.cost or 0) > 0 and card.cost > avail then
        error(string.format("cannot afford %s (cost $%d, available $%d)", extract_card_name(card), card.cost, avail))
    end

    if buy_and_use then
        if not (card.ability and card.ability.consumeable) then
            error("card is not a consumable; cannot buy_and_use")
        end
        if not card:can_use_consumeable() then
            error("consumable cannot be used right now: " .. extract_card_name(card))
        end
        G.FUNCS.buy_from_shop({ config = { ref_table = card, id = "buy_and_use" } })
        note_action("buy+use " .. extract_card_name(card))
        return { dispatched = true, card = extract_card_name(card), used = true }
    else
        if not G.FUNCS.check_for_buy_space(card) then
            error("no space available to buy " .. extract_card_name(card))
        end
        G.FUNCS.buy_from_shop({ config = { ref_table = card } })
        note_action("buy " .. extract_card_name(card))
        return { dispatched = true, card = extract_card_name(card), used = false }
    end
end

function HANDLERS.shop_redeem(params)
    local ready, reason = check_readiness()
    if G.STATE ~= G.STATES.SHOP then
        error("shop_redeem requires SHOP state (current: " .. state_name(G.STATE) .. ")")
    end
    if not ready then error("game is not ready: " .. tostring(reason)) end
    local idx = tonumber(params and params.index)
    if not (G.shop_vouchers and G.shop_vouchers.cards) then error("shop vouchers unavailable") end
    if not idx or math.floor(idx) ~= idx or idx < 1 or idx > #G.shop_vouchers.cards then
        error(string.format("invalid voucher index %s (valid: 1..%d)", tostring(idx), #G.shop_vouchers.cards))
    end
    local card = G.shop_vouchers.cards[idx]
    local avail = (G.GAME.dollars or 0) - (G.GAME.bankrupt_at or 0)
    if (card.cost or 0) > avail then
        error(string.format("cannot afford voucher %s (cost $%d, available $%d)", extract_card_name(card), card.cost, avail))
    end
    G.FUNCS.use_card({ config = { ref_table = card } })
    note_action("redeem " .. extract_card_name(card))
    return { dispatched = true, voucher = extract_card_name(card) }
end

function HANDLERS.shop_open_pack(params)
    local ready, reason = check_readiness()
    if G.STATE ~= G.STATES.SHOP then
        error("shop_open_pack requires SHOP state (current: " .. state_name(G.STATE) .. ")")
    end
    if not ready then error("game is not ready: " .. tostring(reason)) end
    local idx = tonumber(params and params.index)
    if not (G.shop_booster and G.shop_booster.cards) then error("shop boosters unavailable") end
    if not idx or math.floor(idx) ~= idx or idx < 1 or idx > #G.shop_booster.cards then
        error(string.format("invalid booster index %s (valid: 1..%d)", tostring(idx), #G.shop_booster.cards))
    end
    local card = G.shop_booster.cards[idx]
    local avail = (G.GAME.dollars or 0) - (G.GAME.bankrupt_at or 0)
    if (card.cost or 0) > 0 and card.cost > avail then
        error(string.format("cannot afford booster %s (cost $%d, available $%d)", extract_card_name(card), card.cost, avail))
    end
    G.FUNCS.use_card({ config = { ref_table = card } })
    note_action("open " .. extract_card_name(card))
    return { dispatched = true, booster = extract_card_name(card) }
end

function HANDLERS.shop_reroll()
    local ready, reason = check_readiness()
    if G.STATE ~= G.STATES.SHOP then
        error("shop_reroll requires SHOP state (current: " .. state_name(G.STATE) .. ")")
    end
    if not ready then error("game is not ready: " .. tostring(reason)) end
    local rcost = G.GAME.current_round.reroll_cost or 0
    local avail = (G.GAME.dollars or 0) - (G.GAME.bankrupt_at or 0)
    if rcost > 0 and avail < rcost then
        error(string.format("cannot afford reroll (cost $%d, available $%d)", rcost, avail))
    end
    G.FUNCS.reroll_shop({})
    note_action("reroll shop ($" .. tostring(rcost) .. ")")
    return { dispatched = true, cost = rcost }
end

function HANDLERS.shop_next()
    local ready, reason = check_readiness()
    if G.STATE ~= G.STATES.SHOP then
        error("shop_next requires SHOP state (current: " .. state_name(G.STATE) .. ")")
    end
    if not ready then error("game is not ready: " .. tostring(reason)) end
    G.FUNCS.toggle_shop({})
    note_action("leave shop")
    return { dispatched = true }
end

function HANDLERS.pack_pick(params)
    local ready, reason = check_readiness()
    if not is_pack_state(G.STATE) then
        error("pack_pick requires a booster pack state (current: " .. state_name(G.STATE) .. ")")
    end
    if not ready then error("game is not ready: " .. tostring(reason)) end
    local idx = tonumber(params and params.index)
    if not (G.pack_cards and G.pack_cards.cards) then error("pack_cards unavailable") end
    if not idx or math.floor(idx) ~= idx or idx < 1 or idx > #G.pack_cards.cards then
        error(string.format("invalid pack card index %s (valid: 1..%d)", tostring(idx), #G.pack_cards.cards))
    end

    local card = G.pack_cards.cards[idx]
    local targets = params and params.targets
    if targets and type(targets) == "table" and #targets > 0 then
        local _, err = select_hand_indices(targets, false)
        if err then error(err) end
    elseif G.hand and G.hand.cards then
        -- Unhighlight stale selections if no targets specified
        G.hand:unhighlight_all()
    end

    if card.ability and card.ability.set == "Joker" then
        if not ((card.edition and card.edition.negative) or (#G.jokers.cards < G.jokers.config.card_limit)) then
            error("no joker slot available (sell a joker first or skip pack)")
        end
    elseif card.ability and card.ability.consumeable then
        if card.ability.name == "Ankh" and #G.jokers.cards >= G.jokers.config.card_limit then
            error("Ankh requires at least 1 free joker slot in vanilla Balatro")
        end
        if not card:can_use_consumeable() then
            local min_t, max_t = get_consumable_target_bounds(card)
            if max_t > 0 then
                error(string.format("%s requires %d..%d hand card target(s) via --targets", extract_card_name(card), min_t, max_t))
            end
            error(extract_card_name(card) .. " cannot be used right now")
        end
    end

    G.FUNCS.use_card({ config = { ref_table = card } })
    note_action("pack pick " .. extract_card_name(card))
    return { dispatched = true, card = extract_card_name(card) }
end

function HANDLERS.pack_skip()
    local ready, reason = check_readiness()
    if not is_pack_state(G.STATE) then
        error("pack_skip requires a booster pack state (current: " .. state_name(G.STATE) .. ")")
    end
    if not ready then error("game is not ready: " .. tostring(reason)) end
    G.FUNCS.skip_booster({})
    note_action("pack skip")
    return { dispatched = true }
end

function HANDLERS.use_consumable(params)
    local ready, reason = check_readiness()
    if not ready then error("game is not ready: " .. tostring(reason)) end
    if not (G.consumeables and G.consumeables.cards) then
        error("consumables area unavailable")
    end
    local idx = tonumber(params and params.index)
    if not idx or math.floor(idx) ~= idx or idx < 1 or idx > #G.consumeables.cards then
        error(string.format("invalid consumable index %s (valid: 1..%d)", tostring(idx), #G.consumeables.cards))
    end
    local card = G.consumeables.cards[idx]
    local targets = params and params.targets
    if targets and type(targets) == "table" and #targets > 0 then
        local _, err = select_hand_indices(targets, false)
        if err then error(err) end
    end
    if card.ability and card.ability.name == "Ankh" and #G.jokers.cards >= G.jokers.config.card_limit then
        error("Ankh requires at least 1 free joker slot in vanilla Balatro")
    end
    if not card:can_use_consumeable() then
        local min_t, max_t = get_consumable_target_bounds(card)
        if max_t > 0 then
            error(string.format("%s requires %d..%d hand card target(s) via --targets (and hand must be visible)", extract_card_name(card), min_t, max_t))
        end
        error(extract_card_name(card) .. " cannot be used right now")
    end
    G.FUNCS.use_card({ config = { ref_table = card } })
    note_action("use " .. extract_card_name(card))
    return { dispatched = true, card = extract_card_name(card) }
end

function HANDLERS.sell(params)
    local ready, reason = check_readiness()
    if not ready then error("game is not ready: " .. tostring(reason)) end
    local area_name = string.lower(tostring((params and params.area) or "jokers"))
    local area = nil
    if area_name == "jokers" or area_name == "joker" then
        area = G.jokers
    elseif area_name == "consumables" or area_name == "consumable" then
        area = G.consumeables
    else
        error("sell area must be 'jokers' or 'consumables'")
    end
    if not (area and area.cards) then error("area unavailable: " .. area_name) end
    local idx = tonumber(params and params.index)
    if not idx or math.floor(idx) ~= idx or idx < 1 or idx > #area.cards then
        error(string.format("invalid %s index %s (valid: 1..%d)", area_name, tostring(idx), #area.cards))
    end
    local card = area.cards[idx]
    if not card:can_sell_card() then
        error(extract_card_name(card) .. " cannot be sold (e.g. Eternal)")
    end
    local cname = extract_card_name(card)
    local price = card.sell_cost or 0
    G.FUNCS.sell_card({ config = { ref_table = card } })
    note_action("sell " .. cname .. " (+$" .. tostring(price) .. ")")
    return { dispatched = true, card = cname, sell_cost = price }
end

-- TCP Server lifecycle
local function start_server()
    if Bridge.started then return end
    Bridge.started = true
    if not ok_sock or not socket then
        Bridge.start_error = "luasocket unavailable"
        return
    end
    local srv, err = socket.tcp()
    if not srv then
        Bridge.start_error = "socket.tcp failed: " .. tostring(err)
        return
    end
    srv:setoption("reuseaddr", true)
    local ok_bind, berr = srv:bind(Bridge.host, Bridge.port)
    if not ok_bind then
        pcall(srv.close, srv)
        Bridge.start_error = "bind failed on " .. Bridge.host .. ":" .. tostring(Bridge.port) .. " (" .. tostring(berr) .. ")"
        return
    end
    local ok_l, lerr = srv:listen(8)
    if not ok_l then
        pcall(srv.close, srv)
        Bridge.start_error = "listen failed: " .. tostring(lerr)
        return
    end
    srv:settimeout(0)
    Bridge.server = srv
end

local function close_client(idx)
    local c = Bridge.clients[idx]
    if c then
        Bridge.buffers[c] = nil
        pcall(c.close, c)
        table.remove(Bridge.clients, idx)
    end
end

local function send_all(client, data)
    local total = #data
    local sent = 0
    client:settimeout(0.5)
    while sent < total do
        local n, err, partial = client:send(data, sent + 1, total)
        if n then
            sent = n
        elseif partial and partial > sent then
            sent = partial
        else
            client:settimeout(0)
            return false, err
        end
    end
    client:settimeout(0)
    return true
end

local function handle_request_line(line)
    Bridge.req_count = Bridge.req_count + 1
    local ok_dec, req = pcall(json.decode, line)
    if not ok_dec or type(req) ~= "table" then
        return json.encode({ id = nil, ok = false, error = "invalid JSON: " .. tostring(req) }) .. "\n"
    end
    local id = req.id
    local method = req.method
    local params = req.params or {}
    local fn = type(method) == "string" and HANDLERS[method] or nil
    if not fn then
        return json.encode({ id = id, ok = false, error = "unknown method: " .. tostring(method) }) .. "\n"
    end

    local ok_call, result = pcall(fn, params)
    if ok_call then
        local ok_enc, encoded = pcall(json.encode, { id = id, ok = true, result = result })
        if ok_enc then
            return encoded .. "\n"
        else
            return json.encode({ id = id, ok = false, error = "json encode error: " .. tostring(encoded) }) .. "\n"
        end
    else
        local msg = tostring(result):gsub("^.-:%d+:%s*", "")
        return json.encode({ id = id, ok = false, error = msg }) .. "\n"
    end
end

local function poll_server(dt)
    if not Bridge.started then
        start_server()
    end
    if Bridge.last_action_timer > 0 then
        Bridge.last_action_timer = math.max(0, Bridge.last_action_timer - (dt or 0))
        if Bridge.last_action_timer == 0 then
            Bridge.last_action = nil
        end
    end
    if not Bridge.server then return end

    -- Accept any pending connections
    for _ = 1, 8 do
        local client = Bridge.server:accept()
        if not client then break end
        client:settimeout(0)
        pcall(client.setoption, client, "tcp-nodelay", true)
        Bridge.clients[#Bridge.clients + 1] = client
        Bridge.buffers[client] = ""
    end

    -- Read lines from connected clients (iterate backwards so removal is safe)
    for i = #Bridge.clients, 1, -1 do
        local c = Bridge.clients[i]
        local closed = false
        for _ = 1, 8 do
            local line, err, partial = c:receive("*l")
            if line then
                local full = (Bridge.buffers[c] or "") .. line
                Bridge.buffers[c] = ""
                if trim(full) ~= "" then
                    local resp = handle_request_line(full)
                    local ok_s = send_all(c, resp)
                    if not ok_s then
                        closed = true
                        break
                    end
                end
            else
                if partial and #partial > 0 then
                    Bridge.buffers[c] = (Bridge.buffers[c] or "") .. partial
                end
                if err == "closed" then
                    closed = true
                end
                break
            end
        end
        if closed then
            close_client(i)
        end
    end
end

local function shutdown_server()
    for i = #Bridge.clients, 1, -1 do
        close_client(i)
    end
    if Bridge.server then
        pcall(Bridge.server.close, Bridge.server)
        Bridge.server = nil
    end
end

-- Subtle non-intrusive status badge (toggle with F12)
local function ensure_font()
    if Bridge.font or Bridge.font_failed then return end
    local ok, f = pcall(love.graphics.newFont, "resources/fonts/NotoSansSC-Bold.ttf", 13)
    if ok and f then
        Bridge.font = f
    else
        Bridge.font_failed = true
        local ok2, def = pcall(love.graphics.getFont)
        if ok2 and def then Bridge.font = def end
    end
end

local function find_joker_limit_element()
    if not (G and G.STATE and G.STATES and G.STATE ~= G.STATES.MENU and G.STATE ~= G.STATES.SPLASH) then
        return nil, nil
    end
    local jokers = G.jokers
    if not (jokers and jokers.states and jokers.states.visible) then
        return nil, nil
    end
    local uibox = jokers.children and jokers.children.area_uibox
    if not (uibox and uibox.states and uibox.states.visible and uibox.UIRoot and uibox.UIRoot.children) then
        return nil, nil
    end
    local row = uibox.UIRoot.children[2]
    if not (row and row.children) then
        return uibox, nil
    end
    local limit_el = nil
    for i = 1, #row.children do
        local child = row.children[i]
        if child and child.config and child.config.ref_value == "card_limit" then
            limit_el = child
            break
        end
    end
    limit_el = limit_el or row.children[4]
    return uibox, limit_el
end

local function compute_badge_position(tw, th)
    local uibox, limit_el = find_joker_limit_element()
    if uibox and G.jokers and G.jokers.VT then
        local tile_px = (G.TILESCALE or 1) * (G.TILESIZE or 20)
        local cont = (G.jokers.container and G.jokers.container ~= G.jokers) and G.jokers.container or nil
        local cx = (cont and cont.T and cont.T.x) or 0
        local cy = (cont and cont.T and cont.T.y) or 0
        local x, y
        if limit_el and limit_el.VT then
            x = (cx + limit_el.VT.x + limit_el.VT.w) * tile_px + 8
            y = (cy + limit_el.VT.y + limit_el.VT.h * 0.5) * tile_px - th * 0.5
        else
            x = (cx + G.jokers.VT.x) * tile_px + 48
            y = (cy + G.jokers.VT.y + G.jokers.VT.h) * tile_px + 2
        end
        local sw, sh = love.graphics.getWidth(), love.graphics.getHeight()
        x = math.max(4, math.min(x, sw - tw - 4))
        y = math.max(4, math.min(y, sh - th - 4))
        return x, y
    end
    return 10, 8
end

local function draw_badge()
    if not Bridge.show_badge then return end
    ensure_font()
    love.graphics.push("all")
    love.graphics.setCanvas()
    love.graphics.origin()
    if Bridge.font then love.graphics.setFont(Bridge.font) end

    local status_str
    local fg
    if Bridge.server then
        status_str = "Github : srdpersonal"
        fg = { 0.45, 0.95, 0.65, 0.95 }
    elseif Bridge.start_error then
        status_str = "AI Bridge ERR: " .. tostring(Bridge.start_error)
        fg = { 1.0, 0.45, 0.45, 0.95 }
    else
        status_str = "AI Bridge: starting..."
        fg = { 0.9, 0.9, 0.5, 0.95 }
    end

    local tw = (Bridge.font and Bridge.font:getWidth(status_str) or 160) + 18
    local th = 22
    local x, y = compute_badge_position(tw, th)
    love.graphics.setColor(0.05, 0.08, 0.12, 0.78)
    love.graphics.rectangle("fill", x, y, tw, th, 6, 6)
    love.graphics.setColor(fg[1], fg[2], fg[3], fg[4])
    love.graphics.print(status_str, x + 9, y + 3)
    love.graphics.pop()
end

-- Hook LÖVE callbacks cleanly without replacing game behavior
local orig_update = love.update
function love.update(dt)
    if orig_update then
        orig_update(dt)
    end
    pcall(poll_server, dt)
end

local orig_draw = love.draw
function love.draw()
    if orig_draw then
        orig_draw()
    end
    pcall(draw_badge)
end

local orig_keypressed = love.keypressed
function love.keypressed(key, scancode, isrepeat)
    if key == "f12" then
        Bridge.show_badge = not Bridge.show_badge
    end
    if orig_keypressed then
        return orig_keypressed(key, scancode, isrepeat)
    end
end

local orig_quit = love.quit
function love.quit()
    pcall(shutdown_server)
    if orig_quit then
        return orig_quit()
    end
end
