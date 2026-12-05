-- Balatro Trainer v0.3 (Hands, Discards, Money, Slots, Hand Size & Unlock All)
-- Injected via main.lua: require "cheat/trainer"

local Trainer = {
    visible = false,
    inf_hands = false,
    inf_discards = false,
    inf_money = false,
    lock_hands_val = 5,
    lock_discards_val = 5,
    lock_money_val = 100,
    unlock_confirm_timer = 0,
    unlock_confirm_mode = nil,
    toast_text = nil,
    toast_timer = 0,
    font = nil,
    font_small = nil,
    font_failed = false,
}

local function set_toast(msg)
    Trainer.toast_text = msg
    Trainer.toast_timer = 2.0
end

local function in_run()
    return G and G.GAME and G.GAME.current_round and G.GAME.round_resets and G.HUD
end

local function ensure_fonts()
    if Trainer.font or Trainer.font_failed then
        return
    end
    local ok, f1 = pcall(love.graphics.newFont, "resources/fonts/NotoSansSC-Bold.ttf", 18)
    local ok2, f2 = pcall(love.graphics.newFont, "resources/fonts/NotoSansSC-Bold.ttf", 14)
    if ok and f1 then
        Trainer.font = f1
        Trainer.font_small = (ok2 and f2) or f1
    else
        Trainer.font_failed = true
        local ok3, def = pcall(love.graphics.getFont)
        if ok3 and def then
            Trainer.font = def
            Trainer.font_small = def
        end
    end
end

local function refresh_hud()
    if not (G and G.HUD) then return end
    local h_ui = G.HUD:get_UIE_by_ID('hand_UI_count')
    if h_ui and h_ui.config and h_ui.config.object then
        h_ui.config.object:update()
    end
    local d_ui = G.HUD:get_UIE_by_ID('discard_UI_count')
    if d_ui and d_ui.config and d_ui.config.object then
        d_ui.config.object:update()
    end
    local m_ui = G.HUD:get_UIE_by_ID('dollar_text_UI')
    if m_ui and m_ui.config and m_ui.config.object then
        m_ui.config.object:update()
    end
    G.HUD:recalculate()
end

local function mod_hands(delta)
    if not in_run() then
        set_toast("请先进入一局游戏")
        return
    end
    local cur = G.GAME.current_round.hands_left or 0
    if delta < 0 and cur <= 0 then
        set_toast("当前出牌次数已为 0")
        return
    end
    if cur + delta < 0 then
        delta = -cur
    end
    if type(ease_hands_played) == "function" then
        ease_hands_played(delta, true)
    else
        G.GAME.current_round.hands_left = cur + delta
        refresh_hud()
    end
    local now = G.GAME.current_round.hands_left or 0
    if Trainer.inf_hands and now > Trainer.lock_hands_val then
        Trainer.lock_hands_val = now
    end
    set_toast(string.format("当前出牌次数: %d (%+d)", now, delta))
end

local function mod_discards(delta)
    if not in_run() then
        set_toast("请先进入一局游戏")
        return
    end
    local cur = G.GAME.current_round.discards_left or 0
    if delta < 0 and cur <= 0 then
        set_toast("当前弃牌次数已为 0")
        return
    end
    if cur + delta < 0 then
        delta = -cur
    end
    if type(ease_discard) == "function" then
        ease_discard(delta, true, false)
    else
        G.GAME.current_round.discards_left = cur + delta
        refresh_hud()
    end
    local now = G.GAME.current_round.discards_left or 0
    if Trainer.inf_discards and now > Trainer.lock_discards_val then
        Trainer.lock_discards_val = now
    end
    set_toast(string.format("当前弃牌次数: %d (%+d)", now, delta))
end

local function mod_base_hands(delta)
    if not in_run() then
        set_toast("请先进入一局游戏")
        return
    end
    local cur = G.GAME.round_resets.hands or 1
    local nxt = math.max(1, cur + delta)
    G.GAME.round_resets.hands = nxt
    set_toast(string.format("每回合基础出牌次数: %d", nxt))
end

local function mod_base_discards(delta)
    if not in_run() then
        set_toast("请先进入一局游戏")
        return
    end
    local cur = G.GAME.round_resets.discards or 0
    local nxt = math.max(0, cur + delta)
    G.GAME.round_resets.discards = nxt
    set_toast(string.format("每回合基础弃牌次数: %d", nxt))
end

local function mod_money(delta)
    if not (in_run() and G.GAME.dollars ~= nil) then
        set_toast("请先进入一局游戏")
        return
    end
    local cur = G.GAME.dollars or 0
    if cur + delta < 0 then
        delta = -cur
    end
    if delta == 0 then
        set_toast("当前金额已为 $0")
        return
    end
    if type(ease_dollars) == "function" then
        ease_dollars(delta, true)
    else
        G.GAME.dollars = cur + delta
        refresh_hud()
    end
    local now = G.GAME.dollars or 0
    if Trainer.inf_money and now > Trainer.lock_money_val then
        Trainer.lock_money_val = now
    end
    set_toast(string.format("当前金额: $%d (%+d)", now, delta))
end

local function mod_joker_slots(delta)
    if not (in_run() and G.jokers and G.jokers.config) then
        set_toast("请先进入一局游戏")
        return
    end
    local cur = G.jokers.config.card_limit or 5
    local nxt = math.max(1, cur + delta)
    local actual = nxt - cur
    if actual == 0 then
        set_toast("小丑槽位已达下限 (1)")
        return
    end
    G.jokers.config.card_limit = nxt
    if G.jokers.config.real_card_limit then
        G.jokers.config.real_card_limit = nxt
    end
    if type(play_sound) == "function" then pcall(play_sound, 'chips2') end
    set_toast(string.format("小丑槽位: %d (%+d)", nxt, actual))
end

local function mod_hand_size(delta)
    if not (in_run() and G.hand and G.hand.config) then
        set_toast("请先进入一局游戏")
        return
    end
    local cur = G.hand.config.real_card_limit or G.hand.config.card_limit or 8
    local nxt = math.max(1, cur + delta)
    local actual = nxt - cur
    if actual == 0 then
        set_toast("手牌上限已达下限 (1)")
        return
    end
    if type(G.hand.change_size) == "function" then
        G.hand:change_size(actual)
    else
        G.hand.config.real_card_limit = nxt
        G.hand.config.card_limit = nxt
    end
    if type(play_sound) == "function" then pcall(play_sound, 'chips2') end
    set_toast(string.format("手牌上限: %d (%+d)", nxt, actual))
end

local function toggle_inf_hands()
    Trainer.inf_hands = not Trainer.inf_hands
    if Trainer.inf_hands then
        if in_run() then
            local cur = G.GAME.current_round.hands_left or 0
            Trainer.lock_hands_val = math.max(1, cur)
        else
            Trainer.lock_hands_val = 5
        end
        set_toast("无限出牌: 开启 (锁定 >= " .. Trainer.lock_hands_val .. ")")
    else
        set_toast("无限出牌: 关闭")
    end
end

local function toggle_inf_discards()
    Trainer.inf_discards = not Trainer.inf_discards
    if Trainer.inf_discards then
        if in_run() then
            local cur = G.GAME.current_round.discards_left or 0
            Trainer.lock_discards_val = math.max(1, cur)
        else
            Trainer.lock_discards_val = 5
        end
        set_toast("无限弃牌: 开启 (锁定 >= " .. Trainer.lock_discards_val .. ")")
    else
        set_toast("无限弃牌: 关闭")
    end
end

local function toggle_inf_money()
    Trainer.inf_money = not Trainer.inf_money
    if Trainer.inf_money then
        if in_run() and G.GAME.dollars ~= nil then
            Trainer.lock_money_val = math.max(100, G.GAME.dollars)
        else
            Trainer.lock_money_val = 100
        end
        set_toast("金额锁定: 开启 (锁定 >= $" .. Trainer.lock_money_val .. ")")
    else
        set_toast("金额锁定: 关闭")
    end
end

local function unlock_pool(pool)
    local count = 0
    if type(pool) ~= "table" then return 0 end
    for _, v in pairs(pool) do
        if type(v) == "table" and not v.demo and not v.wip then
            v.alerted = true
            v.discovered = true
            v.unlocked = true
            count = count + 1
        end
    end
    return count
end

local function unlock_all(full)
    if not (G and G.P_CENTERS and G.PROFILES and G.SETTINGS and G.SETTINGS.profile) then
        set_toast("游戏数据尚未就绪")
        return
    end
    local prof = G.PROFILES[G.SETTINGS.profile]
    if not prof then
        set_toast("未找到当前存档配置")
        return
    end

    local mode = full and "full" or "cards"
    if Trainer.unlock_confirm_mode ~= mode or Trainer.unlock_confirm_timer <= 0 then
        Trainer.unlock_confirm_mode = mode
        Trainer.unlock_confirm_timer = 3.0
        if full then
            set_toast("再次按下 Shift+F11 确认完全解锁 (会禁用成就, 3 秒内)")
        else
            set_toast("再次按下 F11 确认解锁全部卡牌 (3 秒内)")
        end
        return
    end

    Trainer.unlock_confirm_mode = nil
    Trainer.unlock_confirm_timer = 0

    local total = 0
    total = total + unlock_pool(G.P_CENTERS)
    total = total + unlock_pool(G.P_BLINDS)
    total = total + unlock_pool(G.P_TAGS)

    if G.CHALLENGES then
        prof.challenges_unlocked = #G.CHALLENGES
    end
    if full then
        prof.all_unlocked = true
    end

    if type(set_profile_progress) == "function" then pcall(set_profile_progress) end
    if type(set_discover_tallies) == "function" then pcall(set_discover_tallies) end
    if type(G.save_progress) == "function" then pcall(G.save_progress, G) end
    if G.FILE_HANDLER then
        G.FILE_HANDLER.force = true
    end

    if full then
        set_toast(string.format("已完全解锁 %d 项 (含全部赌注/挑战，成就已禁用)", total))
    else
        set_toast(string.format("已解锁并发现全部卡牌 (%d 项)，成就保持可用", total))
    end
end

local function handle_key(key)
    if G and G.CONTROLLER and G.CONTROLLER.text_input_hook then
        return false
    end
    local shift = love.keyboard.isDown("lshift", "rshift")

    if key == "f1" then
        Trainer.visible = not Trainer.visible
        return true
    elseif key == "f2" then
        pcall(shift and mod_base_hands or mod_hands, 1)
        return true
    elseif key == "f3" then
        pcall(shift and mod_base_hands or mod_hands, -1)
        return true
    elseif key == "f4" then
        pcall(toggle_inf_money)
        return true
    elseif key == "f5" then
        pcall(shift and mod_base_discards or mod_discards, 1)
        return true
    elseif key == "f6" then
        pcall(shift and mod_base_discards or mod_discards, -1)
        return true
    elseif key == "f7" then
        pcall(toggle_inf_hands)
        return true
    elseif key == "f8" then
        pcall(toggle_inf_discards)
        return true
    elseif key == "f9" then
        pcall(mod_money, shift and 100 or 10)
        return true
    elseif key == "f10" then
        pcall(mod_money, shift and -100 or -10)
        return true
    elseif key == "f11" then
        pcall(unlock_all, shift)
        return true
    elseif key == "]" or key == "}" then
        pcall(mod_joker_slots, shift and 5 or 1)
        return true
    elseif key == "[" or key == "{" then
        pcall(mod_joker_slots, shift and -5 or -1)
        return true
    elseif key == "=" or key == "+" then
        pcall(mod_hand_size, shift and 5 or 1)
        return true
    elseif key == "-" or key == "_" then
        pcall(mod_hand_size, shift and -5 or -1)
        return true
    end
    return false
end

local function update_trainer(dt)
    local step = dt or 0
    if Trainer.toast_timer > 0 then
        Trainer.toast_timer = math.max(0, Trainer.toast_timer - step)
        if Trainer.toast_timer == 0 then
            Trainer.toast_text = nil
        end
    end
    if Trainer.unlock_confirm_timer > 0 then
        Trainer.unlock_confirm_timer = math.max(0, Trainer.unlock_confirm_timer - step)
        if Trainer.unlock_confirm_timer == 0 then
            Trainer.unlock_confirm_mode = nil
        end
    end

    if not in_run() then return end

    local changed = false
    if Trainer.inf_hands then
        local target = math.max(1, Trainer.lock_hands_val or 5)
        local cur = G.GAME.current_round.hands_left or 0
        if cur < target then
            G.GAME.current_round.hands_left = target
            changed = true
        end
    end
    if Trainer.inf_discards then
        local target = math.max(1, Trainer.lock_discards_val or 5)
        local cur = G.GAME.current_round.discards_left or 0
        if cur < target then
            G.GAME.current_round.discards_left = target
            changed = true
        end
    end
    if Trainer.inf_money and G.GAME.dollars ~= nil then
        local target = math.max(0, Trainer.lock_money_val or 100)
        if G.GAME.dollars < target then
            G.GAME.dollars = target
            changed = true
        end
    end
    if changed then
        pcall(refresh_hud)
    end
end

local function draw_overlay()
    if not Trainer.visible and not Trainer.toast_text then
        return
    end
    ensure_fonts()

    love.graphics.push('all')
    love.graphics.setCanvas()
    love.graphics.origin()

    local helps = {
        "F1: 显示/隐藏面板",
        "F2 / F3: 当前出牌 +1 / -1",
        "F5 / F6: 当前弃牌 +1 / -1",
        "Shift+F2/F3: 基础出牌 +1 / -1",
        "Shift+F5/F6: 基础弃牌 +1 / -1",
        "F9 / F10: 金额 +10 / -10 (Shift: ±100)",
        "F4 / F7 / F8: 锁定金额 / 出牌 / 弃牌",
        "] / [: 小丑槽位 +1 / -1 (Shift: ±5)",
        "= / -: 手牌上限 +1 / -1 (Shift: ±5)",
        "F11: 解锁全部卡牌 (按两次确认)",
        "Shift+F11: 完全解锁 (禁用成就)",
    }

    local x, y, w = 16, 16, 400
    local h = 40 + 4 * 22 + 4 + 3 * 22 + 8 + #helps * 20 + 12

    if Trainer.visible then
        love.graphics.setColor(0.06, 0.08, 0.12, 0.86)
        love.graphics.rectangle("fill", x, y, w, h, 8, 8)
        love.graphics.setColor(0.35, 0.65, 1.0, 0.9)
        love.graphics.setLineWidth(1.5)
        love.graphics.rectangle("line", x, y, w, h, 8, 8)

        if Trainer.font then love.graphics.setFont(Trainer.font) end
        love.graphics.setColor(1, 0.85, 0.3, 1)
        love.graphics.print("Balatro 修改器 v0.3", x + 14, y + 10)

        if Trainer.font_small then love.graphics.setFont(Trainer.font_small) end
        local line_y = y + 40
        local lh = 22

        if in_run() then
            local cr = G.GAME.current_round
            local rr = G.GAME.round_resets
            local j_cur = (G.jokers and G.jokers.cards) and #G.jokers.cards or 0
            local j_max = (G.jokers and G.jokers.config and G.jokers.config.card_limit) or 0
            local h_max = (G.hand and G.hand.config and (G.hand.config.real_card_limit or G.hand.config.card_limit)) or 0
            love.graphics.setColor(0.85, 0.95, 1, 1)
            love.graphics.print(string.format("当前出牌: %d   (每回合基础: %d)", cr.hands_left or 0, rr.hands or 0), x + 14, line_y)
            line_y = line_y + lh
            love.graphics.print(string.format("当前弃牌: %d   (每回合基础: %d)", cr.discards_left or 0, rr.discards or 0), x + 14, line_y)
            line_y = line_y + lh
            love.graphics.setColor(1, 0.9, 0.45, 1)
            love.graphics.print(string.format("当前金额: $%d", G.GAME.dollars or 0), x + 14, line_y)
            line_y = line_y + lh
            love.graphics.setColor(0.75, 0.9, 1, 1)
            love.graphics.print(string.format("小丑槽位: %d/%d   手牌上限: %d", j_cur, j_max, h_max), x + 14, line_y)
            line_y = line_y + lh + 4
        else
            love.graphics.setColor(0.75, 0.75, 0.75, 1)
            love.graphics.print("状态: 未在对局中 (开始对局后可改数值)", x + 14, line_y)
            line_y = line_y + lh
            love.graphics.print("提示: 主界面也可按 F11 解锁全卡牌", x + 14, line_y)
            line_y = line_y + lh * 3 + 4
        end

        love.graphics.setColor(Trainer.inf_hands and {0.3, 1, 0.5, 1} or {0.8, 0.8, 0.8, 1})
        love.graphics.print("无限出牌 [F7]: " .. (Trainer.inf_hands and ("开 (>=" .. Trainer.lock_hands_val .. ")") or "关"), x + 14, line_y)
        line_y = line_y + lh

        love.graphics.setColor(Trainer.inf_discards and {0.3, 1, 0.5, 1} or {0.8, 0.8, 0.8, 1})
        love.graphics.print("无限弃牌 [F8]: " .. (Trainer.inf_discards and ("开 (>=" .. Trainer.lock_discards_val .. ")") or "关"), x + 14, line_y)
        line_y = line_y + lh

        love.graphics.setColor(Trainer.inf_money and {0.3, 1, 0.5, 1} or {0.8, 0.8, 0.8, 1})
        love.graphics.print("金额锁定 [F4]: " .. (Trainer.inf_money and ("开 (>=$" .. Trainer.lock_money_val .. ")") or "关"), x + 14, line_y)
        line_y = line_y + lh + 8

        love.graphics.setColor(0.85, 0.88, 0.92, 0.95)
        for _, txt in ipairs(helps) do
            love.graphics.print(txt, x + 14, line_y)
            line_y = line_y + 20
        end
    end

    if Trainer.toast_text and Trainer.toast_timer > 0 then
        if Trainer.font_small then love.graphics.setFont(Trainer.font_small) end
        local alpha = math.min(1, Trainer.toast_timer * 2)
        local ty = Trainer.visible and (y + h + 10) or 16
        local tw = (Trainer.font_small and Trainer.font_small:getWidth(Trainer.toast_text) or 220) + 24
        love.graphics.setColor(0.05, 0.08, 0.12, 0.85 * alpha)
        love.graphics.rectangle("fill", 16, ty, tw, 28, 6, 6)
        love.graphics.setColor(0.4, 0.95, 0.6, alpha)
        love.graphics.print(Trainer.toast_text, 28, ty + 5)
    end

    love.graphics.pop()
end

-- Wrap LÖVE callbacks without replacing original logic
local orig_keypressed = love.keypressed
function love.keypressed(key, scancode, isrepeat)
    local ok, handled = pcall(handle_key, key)
    if ok and handled then
        return
    end
    if orig_keypressed then
        return orig_keypressed(key, scancode, isrepeat)
    end
end

local orig_update = love.update
function love.update(dt)
    if orig_update then
        orig_update(dt)
    end
    pcall(update_trainer, dt)
end

local orig_draw = love.draw
function love.draw()
    if orig_draw then
        orig_draw()
    end
    pcall(draw_overlay)
end
