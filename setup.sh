#!/bin/bash

# 1. Настройка виртуальной памяти (Swap) - Обязательно для 1ГБ ОЗУ
if [ ! -f /swapfile ]; then
    echo "Setting up 2GB Swap..."
    sudo fallocate -l 2G /swapfile
    sudo chmod 600 /swapfile
    sudo mkswap /swapfile
    sudo swapon /swapfile
    echo '/swapfile none swap sw 0 0' | sudo tee -a /etc/fstab
fi

# 2. Установка системных зависимостей
echo "Installing system dependencies..."
sudo apt update
sudo apt install -y python3-pip python3-venv git

# 3. Создание структуры папок
mkdir -p utils cache logs

# 4. Установка Python библиотек и Playwright
echo "Installing Python packages..."
pip3 install aiogram apscheduler playwright
playwright install chromium
playwright install-deps

# 5. Создание файла utils/screenshots.py
echo "Creating screenshots.py..."
cat <<EOF > utils/screenshots.py
import asyncio
from playwright.async_api import async_playwright
import os

async def take_single_screenshot(browser, url, save_path, label, reset_time):
    context = await browser.new_context(user_agent="Mozilla/5.0", viewport={'width': 1280, 'height': 1200})
    page = await context.new_page()
    bad_keywords = ["refreshes every 4 hours", "refreshes every 2 hours", "Normal stock refreshes"]
    try:
        for attempt in range(3):
            await page.goto(url, wait_until="domcontentloaded", timeout=90000)
            await asyncio.sleep(20)
            full_page_text = await page.inner_text("body")
            if reset_time in full_page_text:
                found_bad = [kw for kw in bad_keywords if kw in full_page_text]
                if found_bad and attempt < 2:
                    await asyncio.sleep(15)
                    continue
            container = page.locator("div.border-\\\\[\\\\#0014BD\\\\]").first
            if await container.is_visible():
                await container.screenshot(path=save_path)
                return True
            else:
                await page.screenshot(path=save_path, clip={"x": 300, "y": 200, "width": 700, "height": 800})
                return True
        return False
    except Exception: return False
    finally: await context.close()

async def get_stock_screenshots(normal_path, mirage_path):
    for path in [normal_path, mirage_path]:
        if os.path.exists(path): os.remove(path)
    async with async_playwright() as p:
        browser = await p.chromium.launch(headless=True)
        try:
            tasks = [
                take_single_screenshot(browser, "https://www.gamersberg.com/blox-fruits/stock?tab=normal", normal_path, "Normal", "4:00:00"),
                take_single_screenshot(browser, "https://www.gamersberg.com/blox-fruits/stock?tab=mirage", mirage_path, "Mirage", "2:00:00")
            ]
            results = await asyncio.gather(*tasks)
            return all(results)
        finally:
            await browser.close()
EOF

# 6. Создание файла main.py
echo "Creating main.py..."
cat <<EOF > main.py
import asyncio, logging, os, sys
from datetime import datetime, timedelta, timezone
from aiogram import Bot, Dispatcher, types
from aiogram.filters import Command
from aiogram.types import FSInputFile
from aiogram.exceptions import TelegramBadRequest, TelegramForbiddenError
from apscheduler.schedulers.asyncio import AsyncIOScheduler
from utils.screenshots import get_stock_screenshots

BASE_DIR = os.path.dirname(os.path.abspath(__file__))
LOGS_DIR, CACHE_DIR = os.path.join(BASE_DIR, "logs"), os.path.join(BASE_DIR, "cache")
os.makedirs(LOGS_DIR, exist_ok=True); os.makedirs(CACHE_DIR, exist_ok=True)
NORMAL_PATH, MIRAGE_PATH = os.path.join(CACHE_DIR, "n.png"), os.path.join(CACHE_DIR, "m.png")

logging.basicConfig(level=logging.INFO, format='%(asctime)s - %(message)s',
                    handlers=[logging.FileHandler(os.path.join(LOGS_DIR, "bot.log")), logging.StreamHandler()])

API_TOKEN = '8794336259:AAEXg25LqCNW8enw4pRMSc_xLeKNe0wAy78'
bot = Bot(token=API_TOKEN)
dp = Dispatcher()
scheduler = AsyncIOScheduler()

state = {"subscribed_chats": {-1003497789351, -1003620595542, -1003359626584}, "is_updating": False}
PROMO_TEXT = "\n\n<a href='https://t.me/bloxfruitsspark'>Наш чат</a> | <a href='https://t.me/bloxfruitsparki'>Наш канал</a>"
REMINDER_CHATS = {-1003620595542, -1003359626584}

def get_next_stock_time(h):
    now = datetime.now(timezone.utc)
    nt = now.replace(hour=0, minute=0, second=0, microsecond=0) + timedelta(hours=((now.hour // h) + 1) * h)
    return (nt if nt > now else nt + timedelta(days=1)).astimezone()

async def update_all_data():
    if state["is_updating"]: return False
    state["is_updating"] = True
    try:
        state["next_normal"], state["next_mirage"] = get_next_stock_time(4), get_next_stock_time(2)
        reschedule_notifications()
        return await get_stock_screenshots(NORMAL_PATH, MIRAGE_PATH)
    finally: state["is_updating"] = False

def reschedule_notifications():
    for job in scheduler.get_jobs():
        if job.id in ["n_n", "n_m"]: job.remove()
    scheduler.add_job(send_notify, 'date', run_date=state["next_normal"], args=["normal"], id="n_n")
    scheduler.add_job(send_notify, 'date', run_date=state["next_mirage"], args=["mirage"], id="n_m")

async def send_notify(st):
    await asyncio.sleep(30); success = await update_all_data()
    if not success: await asyncio.sleep(20); await update_all_data()
    for cid in list(state["subscribed_chats"]):
        try:
            p = NORMAL_PATH if st == "normal" else MIRAGE_PATH
            if os.path.exists(p): await bot.send_photo(cid, FSInputFile(p), caption=f"📦 {st.upper()} ОБНОВИЛСЯ!{PROMO_TEXT}", parse_mode="HTML")
        except Exception: state["subscribed_chats"].discard(cid)

async def send_reminder():
    for cid in REMINDER_CHATS:
        try: await bot.send_message(cid, f"🤖 <b>Узнать сток:</b> /stock\n{PROMO_TEXT}", parse_mode="HTML", disable_web_page_preview=True)
        except Exception: pass

@dp.message(Command("stock"))
async def cmd_stock(m: types.Message):
    if os.path.exists(NORMAL_PATH):
        await bot.send_photo(m.chat.id, FSInputFile(NORMAL_PATH), caption=f"📦 Stock{PROMO_TEXT}", parse_mode="HTML")
    else: await m.answer("📸 Скриншот готовится, подождите...")

async def main():
    await update_all_data()
    scheduler.add_job(send_reminder, 'interval', minutes=30)
    scheduler.start(); await dp.start_polling(bot)

if __name__ == "__main__": asyncio.run(main())
EOF

# 7. Запуск бота
echo "Setup complete! Starting bot..."
python3 main.py
