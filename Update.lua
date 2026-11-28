require "import"
import "android.widget.*"
import "com.androlua.*"
import "android.content.Context"
import "android.app.AlertDialog"
import "android.content.DialogInterface"
import "org.json.JSONObject"
import "android.view.WindowManager"
import "android.view.Gravity"
import "android.location.LocationManager"
import "android.location.Geocoder"
import "java.util.Locale"
import "java.net.URLEncoder"
import "android.content.Intent"
import "android.net.Uri"

local prefs = service.getSharedPreferences("SmartSalahTimeSettings", Context.MODE_PRIVATE)
local mainDlg
local openSettings
local updateMainMenu

local function saveSetting(key, value)
    prefs.edit().putString(key, tostring(value)).apply()
end

local function getSetting(key, defValue)
    return prefs.getString(key, defValue)
end

local function encodeURL(str)
    if not str then return "" end
    return URLEncoder.encode(tostring(str), "UTF-8")
end

-- خودکار لوکیشن سکین (GPS/Network + IP Fallback)
local function scanLocation(callback)
    service.speak("Scanning your current location, please wait.")
    local lat, lon = nil, nil

    pcall(function()
        local lm = service.getSystemService(Context.LOCATION_SERVICE)
        if lm then
            local providers = lm.getProviders(true)
            local bestLoc = nil
            for i = 0, providers.size() - 1 do
                local l = lm.getLastKnownLocation(providers.get(i))
                if l then
                    if not bestLoc or l.getAccuracy() < bestLoc.getAccuracy() then
                        bestLoc = l
                    end
                end
            end
            if bestLoc then
                lat = tostring(bestLoc.getLatitude())
                lon = tostring(bestLoc.getLongitude())
            end
        end
    end)

    if lat and lon then
        saveSetting("lat", lat)
        saveSetting("lon", lon)
        saveSetting("useCoords", "true")

        local city, country = nil, nil
        pcall(function()
            local geocoder = Geocoder(service, Locale.getDefault())
            local addrs = geocoder.getFromLocation(tonumber(lat), tonumber(lon), 1)
            if addrs and addrs.size() > 0 then
                local addr = addrs.get(0)
                city = addr.getLocality() or addr.getSubAdminArea() or addr.getAdminArea()
                country = addr.getCountryName()
            end
        end)

        if city and city ~= "" then
            saveSetting("city", city)
            saveSetting("country", country or "Pakistan")
            service.speak("Location detected: " .. city)
            if callback then callback(true, city, country or "") end
            return
        else
            local revUrl = "https://nominatim.openstreetmap.org/reverse?format=json&lat=" .. lat .. "&lon=" .. lon
            Http.get(revUrl, nil, "UTF-8", {["User-Agent"]="SmartSalahTimes/1.0"}, function(code, content)
                if code == 200 and content then
                    pcall(function()
                        local j = JSONObject(content)
                        local addr = j.optJSONObject("address")
                        if addr then
                            city = addr.optString("city", "")
                            if city == "" then city = addr.optString("town", "") end
                            if city == "" then city = addr.optString("village", "") end
                            if city == "" then city = addr.optString("county", "Current Location") end
                            country = addr.optString("country", "Pakistan")
                            saveSetting("city", city)
                            saveSetting("country", country)
                        end
                    end)
                end
                local finalCity = getSetting("city", "Current Location")
                service.speak("Location detected: " .. finalCity)
                if callback then callback(true, finalCity, getSetting("country", "")) end
            end)
            return
        end
    end

    -- اگر GPS سے لوکیشن نہ ملے تو IP کے ذریعے سکین کریں
    Http.get("https://ipwho.is/", nil, "UTF-8", {["User-Agent"]="SmartSalahTimes/1.0"}, function(code, content)
        if code == 200 and content then
            local j = JSONObject(content)
            if j.optBoolean("success") then
                local city = j.optString("city", "Unknown")
                local country = j.optString("country", "Unknown")
                local ipLat = tostring(j.optDouble("latitude", 0))
                local ipLon = tostring(j.optDouble("longitude", 0))
                saveSetting("city", city)
                saveSetting("country", country)
                if ipLat ~= "0" and ipLon ~= "0" then
                    saveSetting("lat", ipLat)
                    saveSetting("lon", ipLon)
                    saveSetting("useCoords", "true")
                else
                    saveSetting("useCoords", "false")
                end
                service.speak("Location detected: " .. city)
                if callback then callback(true, city, country) end
                return
            end
        end
        service.speak("Unable to detect location automatically. Please check GPS or internet.")
        if callback then callback(false, getSetting("city", "Not Set"), getSetting("country", "")) end
    end)
end

local function selectOption(title, key, options, values)
    table.insert(options, "[Back]")
    local layout = {ListView, id="optList", layout_width="fill", layout_height="fill"}
    local dlg = LuaDialog(service)
    dlg.View = loadlayout(layout)
    optList.adapter = SingleLineAdapter(service, String(options))
    dlg.setTitle(title)
    dlg.setCanceledOnTouchOutside(false)
    dlg.setOnKeyListener(DialogInterface.OnKeyListener{
        onKey=function(d, k, ev)
            if k == 4 and ev.getAction() == 1 then
                dlg.dismiss()
                openSettings()
                return true
            end
            return false
        end
    })
    optList.onItemClick = function(l, v, pos)
        if pos == #options - 1 then
            dlg.dismiss()
            openSettings()
            return
        end
        saveSetting(key, values[pos + 1])
        service.speak(options[pos + 1] .. " Selected")
    end
    dlg.show()
end

local function showTimes()
    local city = getSetting("city", "Not Set")
    local country = getSetting("country", "Pakistan")
    local method = getSetting("method", "1")
    local school = getSetting("school", "1")
    local useCoords = getSetting("useCoords", "false")
    local lat = getSetting("lat", "")
    local lon = getSetting("lon", "")

    service.speak("Loading " .. city .. " Salah times.")

    local isFetched = false
    local isTimedOut = false
    local timer = Ticker()
    timer.Period = 10000
    timer.onTick = function()
        timer.stop()
        if not isFetched then
            isTimedOut = true
            service.speak("Connection timeout. Process stopped.")
            mainDlg.show()
        end
    end
    timer.start()

    local url
    if useCoords == "true" and lat ~= "" and lon ~= "" then
        url = "https://api.aladhan.com/v1/timings?latitude=" .. encodeURL(lat) .. "&longitude=" .. encodeURL(lon) .. "&method=" .. method .. "&school=" .. school
    else
        url = "https://api.aladhan.com/v1/timingsByCity?city=" .. encodeURL(city) .. "&country=" .. encodeURL(country) .. "&method=" .. method .. "&school=" .. school
    end

    Http.get(url, function(code, content)
        if isTimedOut then return end
        isFetched = true
        timer.stop()
        if code == 200 then
            mainDlg.hide()
            local json = JSONObject(content)
            local data = json.getJSONObject("data")
            local timings = data.getJSONObject("timings")

            local function to12h(t)
                local h, m = t:match("(%d%d):(%d%d)")
                h = tonumber(h)
                local s = h >= 12 and "PM" or "AM"
                h = h % 12
                h = h == 0 and 12 or h
                return string.format("%02d:%s %s", h, m, s)
            end

            local items = {
                "City: " .. city .. (country ~= "" and (", " .. country) or ""),
                "Fajr: " .. to12h(timings.getString("Fajr")),
                "Sunrise: " .. to12h(timings.getString("Sunrise")),
                "Dhuhr: " .. to12h(timings.getString("Dhuhr")),
                "Asr: " .. to12h(timings.getString("Asr")),
                "Maghrib: " .. to12h(timings.getString("Maghrib")),
                "Isha: " .. to12h(timings.getString("Isha")),
                "[Back]"
            }

            local layout = {ListView, id="timeList", layout_width="fill", layout_height="fill"}
            local dlg = LuaDialog(service)
            dlg.View = loadlayout(layout)
            timeList.adapter = SingleLineAdapter(service, String(items))
            dlg.setTitle("Smart Salah Times - " .. city)
            dlg.setCanceledOnTouchOutside(false)
            dlg.setOnKeyListener(DialogInterface.OnKeyListener{
                onKey=function(d, k, ev)
                    if k == 4 and ev.getAction() == 1 then
                        dlg.dismiss()
                        mainDlg.show()
                        return true
                    end
                    return false
                end
            })
            dlg.show()
            timeList.onItemClick = function(l, v, p)
                if p == #items - 1 then
                    dlg.dismiss()
                    mainDlg.show()
                end
            end
        else
            service.speak("Network error or invalid city name. Please check your settings and internet connection.")
        end
    end)
end

openSettings = function()
    local schoolName = getSetting("school", "1") == "0" and "Shafi/Other" or "Hanafi"
    local methods = {["1"]="UIS Karachi", ["2"]="ISNA", ["3"]="MWL", ["4"]="Umm Al-Qura", ["5"]="Egyptian General", ["7"]="Tehran", ["8"]="Dubai", ["13"]="Turkey"}
    local methodIdx = getSetting("method", "1")
    local methodName = methods[methodIdx] or "Unknown"

    local items = {
        "Select City (Current: " .. getSetting("city", "Not Set") .. ")",
        "Set Fiqh (Current: " .. schoolName .. ")",
        "Set Method (Current: " .. methodName .. ")",
        "[Back]"
    }

    local layout = {ListView, id="setList", layout_width="fill", layout_height="fill"}
    local dlg = LuaDialog(service)
    dlg.View = loadlayout(layout)
    setList.adapter = SingleLineAdapter(service, String(items))
    dlg.setTitle("Smart Salah Times - Settings")
    dlg.setCanceledOnTouchOutside(false)
    dlg.setOnKeyListener(DialogInterface.OnKeyListener{
        onKey=function(dialog, keyCode, event)
            if keyCode == 4 and event.getAction() == 1 then
                dlg.dismiss()
                updateMainMenu()
                mainDlg.show()
                return true
            end
            return false
        end
    })
    dlg.show()

    setList.onItemClick = function(l, v)
        local txt = tostring(v.Text)
        if txt == "[Back]" then
            dlg.dismiss()
            updateMainMenu()
            mainDlg.show()
            return
        end
        dlg.dismiss()

        if string.find(txt, "Select City") then
            local edit = EditText(service)
            edit.setHint("Search city...")
            local list = ListView(service)
            local nms, ctrs, lats, lons = {}, {}, {}, {}
            local offset = 0
            local currentQuery = ""
            local function loadCities(q, append)
                if not append then offset = 0 end
                local url = "https://geocoding-api.open-meteo.com/v1/search?name="..encodeURL(q).."&count=50&language=en&format=json"
                Http.get(url, function(c, content)
                    if c == 200 and content ~= nil and content:sub(1,1) == "{" then
                        local j = JSONObject(content)
                        if j.has("results") and not j.isNull("results") then
                            local ary = j.getJSONArray("results")
                            if ary.length() > 0 then
                                if not append then nms, ctrs, lats, lons = {}, {}, {}, {} end
                                for i=0, ary.length()-1 do
                                    local o = ary.getJSONObject(i)
                                    local cityName = o.getString("name")
                                    local countryName = o.has("country") and o.getString("country") or "Unknown"
                                    local cLat = o.has("latitude") and tostring(o.getDouble("latitude")) or ""
                                    local cLon = o.has("longitude") and tostring(o.getDouble("longitude")) or ""
                                    table.insert(nms, cityName .. " (" .. countryName .. ")")
                                    table.insert(ctrs, countryName)
                                    table.insert(lats, cLat)
                                    table.insert(lons, cLon)
                                end
                                local lastPos = list.getFirstVisiblePosition()
                                list.adapter = SingleLineAdapter(service, String(nms))
                                if append then list.setSelection(lastPos) end
                            else
                                if not append then service.speak("No cities found.") end
                            end
                        else
                            if not append then service.speak("No results found. Try another name.") end
                        end
                    else
                        service.speak("Connection failed. Check internet.")
                    end
                end)
            end
            loadCities("a", false)
            edit.addTextChangedListener({
                onTextChanged = function(s)
                    currentQuery = tostring(s)
                    if #currentQuery > 0 then loadCities(currentQuery, false) else loadCities("a", false) end
                end
            })
            list.setOnScrollListener({
                onScrollStateChanged = function(l, state)
                    if state == 0 and list.getLastVisiblePosition() == #nms - 1 then
                        offset = offset + 50
                        loadCities(currentQuery ~= "" and currentQuery or "a", true)
                    end
                end
            })
            local locateBtn = Button(service)
            locateBtn.setText("Scan My Location (GPS / Auto)")
            local backBtn = Button(service)
            backBtn.setText("[Back]")
            local layout = LinearLayout(service)
            layout.setOrientation(1)
            layout.addView(locateBtn)
            layout.addView(edit)
            layout.addView(list)
            layout.addView(backBtn)
            local cityDlg = LuaDialog(service)
            cityDlg.setTitle("Select City")
            cityDlg.setCanceledOnTouchOutside(false)
            cityDlg.setOnKeyListener(DialogInterface.OnKeyListener{
                onKey=function(d, k, ev)
                    if k == 4 and ev.getAction() == 1 then
                        cityDlg.dismiss()
                        openSettings()
                        return true
                    end
                    return false
                end
            })
            cityDlg.setView(layout)
            backBtn.setOnClickListener(function()
                cityDlg.dismiss()
                openSettings()
            end)
            locateBtn.setOnClickListener(function()
                scanLocation(function(ok, city, country)
                    if ok then
                        local resDlg = LuaDialog(service)
                        resDlg.setTitle("Location Found")
                        resDlg.setMessage("City: " .. city .. "\nCountry: " .. country)
                        resDlg.setButton("OK", function()
                            resDlg.dismiss()
                            cityDlg.dismiss()
                            openSettings()
                        end)
                        resDlg.show()
                    end
                end)
            end)
            list.onItemClick = function(l, v, p)
                local full = nms[p + 1]
                saveSetting("city", full:match("^(.-)%s%("))
                saveSetting("country", ctrs[p + 1])
                if lats[p + 1] ~= "" and lons[p + 1] ~= "" then
                    saveSetting("lat", lats[p + 1])
                    saveSetting("lon", lons[p + 1])
                    saveSetting("useCoords", "true")
                else
                    saveSetting("useCoords", "false")
                end
                service.speak("Selected: " .. full)
            end
            cityDlg.show()
        elseif string.find(txt, "Set Fiqh") then
            local opts = {"Shafi, Maliki, Hanbali", "Hanafi"}
            local vals = {"0", "1"}
            selectOption("Select Fiqh for Asr", "school", opts, vals)
        elseif string.find(txt, "Set Method") then
            local opts = {"University of Islamic Sciences, Karachi", "Islamic Society of North America", "Muslim World League", "Umm Al-Qura University, Makkah", "Egyptian General Authority of Survey", "Institute of Geophysics, University of Tehran", "Gulf Region (Dubai)", "Turkey"}
            local vals = {"1", "2", "3", "4", "5", "7", "8", "13"}
            selectOption("Select Calculation Method", "method", opts, vals)
        end
    end
end

local function openUrl(url, label)
    service.speak("Opening " .. label)
    local intent = Intent(Intent.ACTION_VIEW, Uri.parse(url))
    intent.setFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
    service.startActivity(intent)
end

-- الگ سوشل میڈیا سپورٹ سیکشن
local function showSocialMedia()
    local items = {
        "YouTube Channel: All Technology Updates",
        "WhatsApp Group",
        "WhatsApp Channel",
        "[Back]"
    }
    local layout = {ListView, id="socialList", layout_width="fill", layout_height="fill"}
    local dlg = LuaDialog(service)
    dlg.View = loadlayout(layout)
    socialList.adapter = SingleLineAdapter(service, String(items))
    dlg.setTitle("Social Media Support")
    dlg.setCanceledOnTouchOutside(false)
    dlg.setOnKeyListener(DialogInterface.OnKeyListener{
        onKey=function(d, k, ev)
            if k == 4 and ev.getAction() == 1 then
                dlg.dismiss()
                mainDlg.show()
                return true
            end
            return false
        end
    })
    dlg.show()

    socialList.onItemClick = function(l, v, pos)
        local txt = tostring(v.Text)
        if txt == "[Back]" then
            dlg.dismiss()
            mainDlg.show()
        elseif string.find(txt, "YouTube") then
            openUrl("https://www.youtube.com/@0786-e9u", "YouTube Channel")
            dlg.dismiss()
            mainDlg.dismiss()
        elseif string.find(txt, "WhatsApp Group") then
            openUrl("https://chat.whatsapp.com/JGz8fgOFXth9cTWh3IRF7s?s=cl&p=a&iam=2", "WhatsApp Group")
            dlg.dismiss()
            mainDlg.dismiss()
        elseif string.find(txt, "WhatsApp Channel") then
            openUrl("https://whatsapp.com/channel/0029Vb8tKjlK0IBnVVzfv50a", "WhatsApp Channel")
            dlg.dismiss()
            mainDlg.dismiss()
        end
    end
end

-- اباؤٹ سیکشن (مکمل ایک جگہ، پروفیشنل انگلش میں اور بیک جیسچر فکس کے ساتھ)
local function showAbout()
    local context = service
    local scroll = ScrollView(context)
    local layout = LinearLayout(context)
    layout.setOrientation(1)
    layout.setPadding(50, 40, 50, 40)
    scroll.addView(layout)

    local aboutText = [[Smart Salah Times - Version 1.0
Project: Noman Khan
Developed by: All Technology Update

Overview:
Smart Salah Times is a professional, accessibility-focused prayer timing extension designed for Jieshuo Screen Reader. Powered by the Aladhan API, it delivers accurate, real-time daily prayer schedules tailored to your exact geographical location.

Key Features:
• Automatic Location Detection: Upon launch, the extension automatically scans your device's GPS and network location (with IP fallback) to identify your current city and coordinates accurately.
• Manual City Search: Easily search and select any city worldwide through Settings > Select City.
• Customizable Fiqh & Calculation Methods: Supports both Hanafi and Shafi/Maliki/Hanbali Asr timings, along with major global calculation methods including UIS Karachi, ISNA, MWL, Umm Al-Qura, Egyptian General, Tehran, Dubai, and Turkey.
• Screen Reader Friendly: Built for smooth navigation with clear announcements and full Back gesture support.

Note:
Ensure your device location (GPS) and internet connection are enabled for the most accurate prayer timings. For feedback or technical support, please use the Feedback or Social Media Support sections from the main menu.]]

    local tv = TextView(context)
    tv.setText(aboutText)
    tv.setTextSize(16)
    tv.setPadding(0, 10, 0, 20)
    tv.setFocusable(true)
    layout.addView(tv)

    local btnBack = Button(context)
    btnBack.setText("[Back]")
    layout.addView(btnBack)

    local dlg = AlertDialog.Builder(context).setTitle("About - Smart Salah Times").setView(scroll).create()
    dlg.getWindow().setType(WindowManager.LayoutParams.TYPE_ACCESSIBILITY_OVERLAY)
    dlg.setCancelable(true)
    dlg.setCanceledOnTouchOutside(false)
    dlg.setOnKeyListener(DialogInterface.OnKeyListener{
        onKey=function(d, k, ev)
            if k == 4 and ev.getAction() == 1 then
                dlg.dismiss()
                mainDlg.show()
                return true
            end
            return false
        end
    })

    btnBack.setOnClickListener(function()
        dlg.dismiss()
        mainDlg.show()
    end)

    dlg.show()
end

-- فیڈ بیک سیکشن
local function showFeedback()
    local context = service
    local scroll = ScrollView(context)
    local layout = LinearLayout(context)
    layout.setOrientation(1)
    layout.setPadding(50, 40, 50, 40)
    scroll.addView(layout)

    local tv = TextView(context)
    tv.setText("Feedback & Support\n\nFor help, suggestions, or bug reports, contact Noman Khan (All Technology Update) via WhatsApp below.")
    tv.setTextSize(16)
    tv.setPadding(0, 10, 0, 20)
    tv.setFocusable(true)
    layout.addView(tv)

    local btnContact = Button(context)
    btnContact.setText("Contact via WhatsApp")
    layout.addView(btnContact)

    local btnBack = Button(context)
    btnBack.setText("[Back]")
    layout.addView(btnBack)

    local dlg = AlertDialog.Builder(context).setTitle("Feedback").setView(scroll).create()
    dlg.getWindow().setType(WindowManager.LayoutParams.TYPE_ACCESSIBILITY_OVERLAY)
    dlg.setCancelable(true)
    dlg.setCanceledOnTouchOutside(false)
    dlg.setOnKeyListener(DialogInterface.OnKeyListener{
        onKey=function(d, k, ev)
            if k == 4 and ev.getAction() == 1 then
                dlg.dismiss()
                mainDlg.show()
                return true
            end
            return false
        end
    })

    btnContact.setOnClickListener(function()
        openUrl("https://wa.me/923145406759", "WhatsApp")
        dlg.dismiss()
        mainDlg.dismiss()
    end)

    btnBack.setOnClickListener(function()
        dlg.dismiss()
        mainDlg.show()
    end)

    dlg.show()
end

local mainLayout = {ListView, id="mainList", layout_width="fill", layout_height="fill"}
mainDlg = LuaDialog(service)
mainDlg.View = loadlayout(mainLayout)
mainDlg.setTitle("Smart Salah Times")
mainDlg.setCanceledOnTouchOutside(false)
mainDlg.setOnKeyListener(DialogInterface.OnKeyListener{
    onKey=function(dialog, keyCode, event)
        if keyCode == 4 and event.getAction() == 1 then
            mainDlg.dismiss()
            return true
        end
        return false
    end
})

updateMainMenu = function()
    local currentCity = getSetting("city", "Scanning...")
    local mainItems = {
        "Smart Salah Times",
        "Version 1.0",
        "Developed by All Technology Update",
        "Current City: " .. currentCity,
        "Show Salah Times",
        "Scan Location Again",
        "Settings",
        "Social Media Support",
        "About",
        "Feedback",
        "[Back]"
    }
    mainList.adapter = SingleLineAdapter(service, String(mainItems))
end

updateMainMenu()
mainDlg.show()

-- پلگ ان شروع ہوتے ہی خودکار لوکیشن سکین
scanLocation(function(ok, city, country)
    updateMainMenu()
end)

mainList.onItemClick = function(l, v, pos)
    local txt = tostring(v.Text)
    if txt == "[Back]" then
        mainDlg.dismiss()
    elseif txt == "Show Salah Times" then
        showTimes()
    elseif txt == "Scan Location Again" then
        scanLocation(function(ok, city, country)
            updateMainMenu()
        end)
    elseif txt == "Settings" then
        openSettings()
        mainDlg.hide()
    elseif txt == "Social Media Support" then
        showSocialMedia()
        mainDlg.hide()
    elseif txt == "About" then
        showAbout()
        mainDlg.hide()
    elseif txt == "Feedback" then
        showFeedback()
        mainDlg.hide()
    end
end

return true
