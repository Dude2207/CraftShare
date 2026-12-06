-- CraftShare: Auftraege "an alle im Beruf" laufen ueber den Gildenchat.
--
-- Der Besteller schreibt eine kurze Zeile in den Gildenchat. Wer online ist, liest sie sofort mit; wer spaeter
-- online kommt, liest sie beim Einloggen aus dem gespeicherten Gildenchat (Communities, C_Club).
-- Direkte Bestellungen an eine Person laufen unveraendert ueber Addon-Nachrichten und die Post.
--
-- Zeilen (Trenner "^", denn "|" ist im Chat ein Steuerzeichen; der Absender der Chatnachricht ist der Besteller):
--   [CS] N^<zeit36>.<nr>^<beruf>^<rezept>^<ergebnis>^<menge je Herstellung>^<anzahl>^<s|c>^<notiz>^<item:n/item:n>
--        neuer Auftrag; s = Material vom Besteller, c = vom Hersteller; leere Felder bleiben leer
--   [CS] X^<zeit36>.<nr>
--        Auftrag ist nicht mehr offen (angenommen, zurueckgezogen, erledigt)
-- Die Zeilen werden im Chatfenster ausgeblendet. Lange Notizen und Rohstofflisten werden gekuerzt (max. 255 Zeichen).
local ADDON, ns = ...
local C = {}
ns.Chat = C

local TAG = "[CS] "
local DAYS = 14 -- so weit zurueck werden Auftraege aus dem Chatverlauf gelesen

function C.Enabled() return ns.db ~= nil end

-- ---------------------------------------------------------------- Kennung des Auftrags in der Zeile
-- Auftrags-ID = "<Bestellername>-<Zeit>-<Nummer>": der Name steht schon als Absender in der Chatnachricht
local DIGITS = "0123456789abcdefghijklmnopqrstuvwxyz"
local function to36(n)
	if n == 0 then return "0" end
	local s = ""
	while n > 0 do
		local r = n % 36
		s = DIGITS:sub(r + 1, r + 1) .. s
		n = (n - r) / 36
	end
	return s
end

local function token(o)
	local _, t, seq = o.id:match("^(.+)%-(%d+)%-(%d+)$")
	if not t then return end
	return to36(tonumber(t)) .. "." .. seq
end

local function idFrom(name, tok)
	local t36, seq = (tok or ""):match("^(%w+)%.(%d+)$")
	local t = t36 and tonumber(t36, 36)
	if not t then return end
	return name .. "-" .. t .. "-" .. seq
end

local function clean(s) return (tostring(s):gsub("[%^|%*_~`]", " ")) end

-- ---------------------------------------------------------------- Senden
local queue, lastSend = {}, 0

local function flush()
	if #queue == 0 then return end
	if GetTime() - lastSend >= 3 then
		lastSend = GetTime()
		pcall(SendChatMessage, table.remove(queue, 1), "GUILD")
	end
end

local function say(text)
	if not C.Enabled() or not (IsInGuild and IsInGuild()) then return end
	if #queue >= 12 then return end -- nie einen Schwall absetzen
	queue[#queue + 1] = TAG .. text
end

local function newLine(o)
	local tok = token(o)
	if not tok then return end
	local reag = {}
	for _, e in ipairs(o.r) do reag[#reag + 1] = e[1] .. ":" .. e[2] end
	local note, nreag = clean(o.note or ""), #reag
	local function build()
		return table.concat({ "N", tok, o.key, o.rid, o.out or 0, (o.outq or 1) > 1 and o.outq or "", o.qty,
			o.mats == "self" and "s" or "c", note, table.concat(reag, "/", 1, nreag) }, "^")
	end
	local max = 255 - #TAG
	local s = build()
	while #s > max and #note > 0 do note = note:sub(1, math.max(0, #note - 10)); s = build() end
	while #s > max and nreag > 1 do nreag = nreag - 1; s = build() end
	if #s <= max then return s end
end

-- Der Besteller meldet seine Auftraege an alle: einmal "N" beim Anlegen (und erneut, wenn ein zurueckgegebener
-- Auftrag wieder offen ist), "X" sobald er nicht mehr offen ist.
local primed = false
local function scan()
	if not (C.Enabled() and ns.db and ns.db.orders) then return end
	local me = ns.Me()
	for _, o in pairs(ns.db.orders) do
		if o.from == me and o.to == "*" and not o.hold then
			if o.st == "open" then
				if not o.annNew or o.annClosed then
					o.annNew, o.annClosed = true, nil
					local line = primed and newLine(o)
					if line then say(line) end
				end
			elseif o.annNew and not o.annClosed then
				o.annClosed = true
				local tok = primed and token(o)
				if tok then say("X^" .. tok) end
			end
		end
	end
	primed = true -- beim ersten Durchlauf nach dem Login nur den Stand merken
end
C.Poke = scan

-- Ein offener Auftrag wurde zurueckgezogen/erledigt (aus der Historie aufgerufen, nur Besteller)
function C.Result(o, result)
	if result == "released" or result == "declined" then return end
	if o.from ~= ns.Me() or o.to ~= "*" or not o.annNew or o.annClosed then return end
	o.annClosed = true
	local tok = token(o)
	if tok then say("X^" .. tok) end
end

-- ---------------------------------------------------------------- Empfangen
-- Rueckgabe: kurzer Text, was daraus geworden ist (fuer /cs chattest)
local function importNew(p, author)
	local name = ns.ShortName(author or "")
	if name == "" then return "Absender unbekannt" end
	local key, rid, out, qty, mats = p[3], p[4], p[5], p[7], p[8]
	local id = idFrom(name, p[2])
	if not id or not (key and rid and out and qty and mats) then return "Format: Zeile unvollstaendig" end
	if ns.IsMine(name) then return "Absender " .. name .. " ist eine eigene Figur" end
	if ns.db.orders[id] then return "Auftrag ist schon vorhanden" end
	if not ns.Orders.HasProfession(key) then
		return "diese Figur (" .. ns.Me() .. ") hat den Beruf " .. tostring(key) .. " nicht"
	end
	local prof = ns.db.chars[ns.Me()].profs[key]
	local msg = table.concat({ "O", id, "*", key, (prof and prof.name) or key, rid, out,
		(p[6] and p[6] ~= "") and p[6] or "1", qty, mats == "s" and "self" or "crafter", "0", p[9] or "", p[10] or "" }, "|")
	ns.Orders.OnMessage("O", msg, name)
	if ns.db.orders[id] then return "angelegt" end
	return "vom Auftragssystem abgelehnt (Daten ungueltig oder schon erledigt)"
end

local function importClose(p, author)
	local name = ns.ShortName(author or "")
	local id = name ~= "" and idFrom(name, p[2])
	local o = id and ns.db.orders[id]
	-- nur offene Auftraege anderer entfernen (angenommene gehoeren dem, der sie hat)
	if o and o.from == name and o.st == "open" and not ns.IsMine(name) then
		ns.Orders.Remove(o)
		return "entfernt"
	end
	return "nichts zu tun"
end

-- eine Chatzeile auswerten (live, oder zum Testen mit /cs chattest <Absender> <Zeile>)
function C.Feed(msg, author)
	if not C.Enabled() or type(msg) ~= "string" then return "Option aus" end
	local i = msg:find(TAG, 1, true)
	if not i then return "Zeile enthaelt '" .. TAG .. "' nicht" end
	local p = { strsplit("^", msg:sub(i + #TAG)) }
	if p[1] == "N" then return importNew(p, author) end
	if p[1] == "X" then return importClose(p, author) end
	return "unbekannte Art: " .. tostring(p[1])
end

local recv = CreateFrame("Frame")
recv:RegisterEvent("CHAT_MSG_GUILD")
recv:SetScript("OnEvent", function(_, _, msg, author) pcall(C.Feed, msg, author) end)

-- die Zeilen sind nur fuer das Addon: im Chatfenster ausblenden
if ChatFrame_AddMessageEventFilter then
	ChatFrame_AddMessageEventFilter("CHAT_MSG_GUILD", function(_, _, msg)
		if C.Enabled() and type(msg) == "string" and msg:find(TAG, 1, true) then return true end
	end)
end

-- ---------------------------------------------------------------- Gespeicherten Gildenchat nachlesen
-- Das Spiel speichert den Gildenchat (Communities). Das Addon fordert ihn beim Start an und nimmt die Auftraege
-- auf, die waehrend der Abwesenheit hineingeschrieben und noch nicht geschlossen wurden.
local function guildStream()
	if not (C_Club and C_Club.GetGuildClubId and C_Club.GetStreams) then return end
	local ok, club = pcall(C_Club.GetGuildClubId)
	if not ok or not club then return end
	local okS, streams = pcall(C_Club.GetStreams, club)
	if not okS or type(streams) ~= "table" then return end
	for _, s in ipairs(streams) do
		if s.streamType == 1 then return club, s.streamId end -- Enum.ClubStreamType.Guild
	end
end

local histTries = 0

-- Das Spiel liefert den Verlauf erst auf Anfrage (sonst nur beim Oeffnen des Gildenfensters), in Paketen zu ca. 100
local function requestHistory()
	local club, stream = guildStream()
	if not club then return end
	pcall(C_Club.Focus, club, stream)
	pcall(C_Club.RequestMoreMessagesBefore, club, stream, nil, 100)
end

-- aeltere Pakete nachladen, bis DAYS Tage abgedeckt sind (hoechstens 12 Anfragen je Sitzung)
local function requestOlder()
	local club, stream = guildStream()
	if not club or histTries >= 12 then return end
	local ranges = C_Club.GetMessageRanges(club, stream)
	local oldest = type(ranges) == "table" and ranges[#ranges] and ranges[#ranges].oldestMessageId
	if not oldest or (oldest.epoch or 0) / 1e6 < time() - DAYS * 86400 then return end
	histTries = histTries + 1
	pcall(C_Club.RequestMoreMessagesBefore, club, stream, oldest, 100)
end

-- Liefert: Anzahl gefundener CraftShare-Zeilen, Anzahl gelesener Nachrichten
function C.ScanHistory()
	local club, stream = guildStream()
	if not club then return 0, 0 end
	local ranges = C_Club.GetMessageRanges(club, stream)
	if type(ranges) ~= "table" or #ranges == 0 then return 0, 0 end
	local ok, msgs = pcall(C_Club.GetMessagesBefore, club, stream, ranges[#ranges].newestMessageId, 2000)
	if not ok or type(msgs) ~= "table" then return 0, 0 end
	table.sort(msgs, function(a, b)
		local x, y = a.messageId or {}, b.messageId or {}
		if (x.epoch or 0) ~= (y.epoch or 0) then return (x.epoch or 0) < (y.epoch or 0) end
		return (x.position or 0) < (y.position or 0)
	end)
	local since = time() - DAYS * 86400
	local found, open, closed = 0, {}, {}
	for _, x in ipairs(msgs) do
		local content, author = x.content, x.author and x.author.name
		if type(content) == "string" and author and x.messageId and (x.messageId.epoch or 0) / 1e6 > since then
			local i = content:find(TAG, 1, true)
			if i then
				local p = { strsplit("^", content:sub(i + #TAG)) }
				local k = ns.ShortName(author) .. "|" .. tostring(p[2])
				if p[1] == "N" then
					found = found + 1
					open[k], closed[k] = { p, author }, nil
				elseif p[1] == "X" then
					found = found + 1
					open[k], closed[k] = nil, { p, author }
				end
			end
		end
	end
	if C.Enabled() then
		for _, v in pairs(open) do importNew(v[1], v[2]) end
		for _, v in pairs(closed) do importClose(v[1], v[2]) end
	end
	return found, #msgs
end

function C.Debug()
	if not guildStream() then
		ns.Print("Chatverlauf: keine Gilden-Communities gefunden (C_Club).")
		return
	end
	requestHistory()
	C_Timer.After(2, function()
		local found, total = C.ScanHistory()
		ns.Print(string.format("Chatverlauf: %d Nachrichten gelesen, %d CraftShare-Zeilen%s.", total, found,
			C.Enabled() and "" or " (Option aus, nichts importiert)"))
	end)
end

local histFrame = CreateFrame("Frame")
histFrame:RegisterEvent("CLUB_MESSAGE_HISTORY_RECEIVED")
local histPending
histFrame:SetScript("OnEvent", function()
	if not C.Enabled() or histPending then return end
	histPending = true
	C_Timer.After(1, function()
		histPending = nil
		pcall(C.ScanHistory)
		requestOlder()
	end)
end)

-- Beim Start zeitnah nachsehen: sobald die Gilden-Communities bereit sind, Verlauf anfordern und auslesen
local function startup(tries)
	if not C.Enabled() then return end
	if not guildStream() then
		if tries < 20 then C_Timer.After(3, function() startup(tries + 1) end) end
		return
	end
	requestHistory()
	C_Timer.After(3, function() pcall(C.ScanHistory) end)
end

local login = CreateFrame("Frame")
login:RegisterEvent("PLAYER_LOGIN")
login:SetScript("OnEvent", function() C_Timer.After(2, function() startup(0) end) end)

C_Timer.NewTicker(1, flush)
C_Timer.NewTicker(2, scan)
