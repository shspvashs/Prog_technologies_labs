local http_server = require('http.server')
local http_client = require('http.client')
local fiber = require('fiber')

local source_url = os.getenv('SOURCE_URL') or 'http://nginx'
local refresh_period = tonumber(os.getenv('REFRESH_PERIOD') or '300')

box.cfg({
    work_dir = '/var/lib/tarantool',
    wal_mode = 'none',
})

local storage = box.schema.space.create('web_pages', {
    if_not_exists = true,
})

storage:format({
    { name = 'address', type = 'string' },
    { name = 'content', type = 'string' },
    { name = 'mime', type = 'string' },
    { name = 'valid_until', type = 'number' },
})

storage:create_index('primary', {
    parts = { 'address' },
    if_not_exists = true,
})

local function update_page(address)
    local response = http_client.get(source_url .. address)

    if response.status == 200 then
        local mime = response.headers['content-type'] or 'text/plain'

        storage:replace({
            address,
            response.body,
            mime,
            os.time() + refresh_period,
        })

        return true
    end

    return false
end

local function serve(req)
    local address = req.path

    if req.query and req.query ~= '' then
        address = address .. '?' .. req.query
    end

    local saved = storage:get(address)

    if saved and saved.valid_until > os.time() then
        return {
            status = 200,
            headers = {
                ['content-type'] = saved.mime,
                ['x-cache'] = 'HIT',
            },
            body = saved.content,
        }
    end

    if update_page(address) then
        saved = storage:get(address)

        return {
            status = 200,
            headers = {
                ['content-type'] = saved.mime,
                ['x-cache'] = 'MISS',
            },
            body = saved.content,
        }
    end

    if saved then
        return {
            status = 200,
            headers = {
                ['content-type'] = saved.mime,
                ['x-cache'] = 'STALE',
            },
            body = saved.content,
        }
    end

    return {
        status = 502,
        body = 'Source server is unavailable',
    }
end

fiber.create(function()
    while true do
        fiber.sleep(refresh_period)

        for _, saved in storage:pairs() do
            update_page(saved.address)
        end
    end
end)

local server = http_server.new('0.0.0.0', 8080)

server:route({ path = '/' }, serve)
server:route({ path = '/*path' }, serve)

server:start()
