-- Recetas con tiempo de espera, y hechizos que se usan igual (Estudio dedicado, Salero): cuanto
-- dura y, si la comparten (transmutaciones), su categoria.
-- Generado por herramientas/actualizar_datos.py con la build 1.60.1.71309: no tocar a mano.

local _, ns = ...

-- hechizo -> { segundos, categoria compartida }
ns.cooldowns = {
    [11479] = { 3600 },
    [11480] = { 3600 },
    [17187] = { 169200, 310 },
    [17559] = { 82800, 310 },
    [17560] = { 82800, 310 },
    [17561] = { 82800, 310 },
    [17562] = { 82800, 310 },
    [17563] = { 82800, 310 },
    [17564] = { 82800, 310 },
    [17565] = { 82800, 310 },
    [17566] = { 82800, 310 },
    [18560] = { 342000 },
    [19566] = { 255600 },
    [22430] = { 7200, 310 },
    [1225469] = { 82800 },
    [1302508] = { 3600 },
    [1317279] = { 169200, 310 },
}

-- los que se lanzan usando un objeto: hechizo -> { objeto, profesion que pide (0: ninguna) }
ns.cooldownItems = {
    [19566] = { 15846, 165 },
}
