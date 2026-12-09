# ==============================================================================
#  Photo Organizer - API Server & Main Entry Point (Fully Featured)
# ==============================================================================
#
#  This script launches a FastAPI web server with real-time logging via
#  Server-Sent Events (SSE) to provide a responsive user experience for
#  both sorting and face enrollment.
#
# ==============================================================================

#! CRITICAL: This MUST be at the very top before any other imports
# Required for PyInstaller to work correctly with multiprocessing on macOS/Windows
import multiprocessing
if __name__ == "__main__":
    multiprocessing.freeze_support()

import os
import sys

# 从 backend 目录下的 .env 加载环境变量（如 DEEPSEEK_API_KEY），不依赖 python-dotenv
def _load_dotenv():
    env_path = os.path.join(os.path.dirname(os.path.abspath(__file__)), ".env")
    if not os.path.isfile(env_path):
        return
    try:
        with open(env_path, "r", encoding="utf-8") as f:
            for line in f:
                line = line.strip()
                if not line or line.startswith("#") or "=" not in line:
                    continue
                k, _, v = line.partition("=")
                k = k.strip()
                v = v.strip().strip('"').strip("'")
                if k and k not in os.environ:
                    os.environ[k] = v
    except Exception:
        pass

_load_dotenv()

import asyncio
import time
MONGODB_ONLY_READS = os.getenv("MONGODB_ONLY_READS", "0").strip().lower() in {
    "1",
    "true",
    "yes",
    "on",
}
# sqlite 彻底弃用：强制关闭，避免任何回退或创建 DB。
USE_SQLITE = False
MONGODB_ONLY_READS = True
import hashlib
import json
import re
import subprocess
import shutil
import pickle
import logging
import signal
from contextlib import asynccontextmanager
from pathlib import Path
from datetime import datetime
import uuid
import base64
import tempfile
from fastapi import FastAPI, HTTPException, Body, Request, BackgroundTasks, UploadFile, File, Form, Query
from fastapi.staticfiles import StaticFiles
from fastapi.middleware.cors import CORSMiddleware
from fastapi.responses import FileResponse
from pydantic import BaseModel
from typing import Any, Dict, List, Optional, Set
from starlette.responses import StreamingResponse
import asyncio
from sqlalchemy import text as sql_text
from sqlmodel import SQLModel, Field, Session, create_engine, select
from fastapi.concurrency import run_in_threadpool
from anyio import open_file
import uvicorn
from asyncio import Queue, CancelledError # FIX: Import the asyncio Queue and CancelledError
import httpx

logger = logging.getLogger("uvicorn.info")
AMAP_WEB_KEY = os.getenv("AMAP_WEB_KEY", "").strip()
AMAP_BASE_URL = "https://restapi.amap.com/v3"


def _mongodb_target_from_uri(mongodb_uri: str) -> str:
    try:
        from urllib.parse import urlparse

        u = urlparse(mongodb_uri or "")
        host = u.hostname or ""
        port = int(u.port or 27017)
        return f"{host}:{port}" if host else f":{port}"
    except Exception:
        return mongodb_uri or ""


def _mongodb_uri_points_to_localhost(mongodb_uri: str) -> bool:
    """
    Best-effort check: only attempt auto-start when URI targets local mongod.
    Supports common forms like:
      - mongodb://127.0.0.1:27017
      - mongodb://localhost:27017/?...
    """
    try:
        from urllib.parse import urlparse

        u = urlparse(mongodb_uri or "")
        if (u.scheme or "").lower() != "mongodb":
            return False
        host = (u.hostname or "").lower()
        port = int(u.port or 27017)
        return host in {"127.0.0.1", "localhost"} and port == 27017
    except Exception:
        return False


def _mongodb_ping(mongodb_uri: str, timeout_ms: int = 2000) -> bool:
    try:
        from pymongo import MongoClient  # type: ignore

        client = MongoClient(mongodb_uri, serverSelectionTimeoutMS=timeout_ms)
        client.admin.command("ping")
        return True
    except Exception:
        return False


def ensure_mongodb_running_and_ready() -> bool:
    """
    Ensure a local MongoDB is reachable.

    Behavior:
    - Always tries a fast ping first.
    - On Windows, if MONGODB_URI points to localhost and ENABLE_MONGODB_BOOTSTRAP is on,
      it will try to start a MongoDB Windows service (default service name 'MongoDB'
      or env override MONGODB_SERVICE_NAME) and wait for readiness.
    """
    mongodb_uri = os.getenv("MONGODB_URI", "mongodb://127.0.0.1:27017").strip() or "mongodb://127.0.0.1:27017"
    if _mongodb_ping(mongodb_uri):
        logger.info("MongoDB connected: %s", _mongodb_target_from_uri(mongodb_uri))
        return True

    if sys.platform != "win32":
        return False

    # Only auto-start for explicit bootstrap setups, to avoid surprising behavior.
    enable_bootstrap = os.getenv("ENABLE_MONGODB_BOOTSTRAP", "0").strip().lower() in {"1", "true", "yes", "on"}
    if not enable_bootstrap:
        return False

    if not _mongodb_uri_points_to_localhost(mongodb_uri):
        return False

    service_name = os.getenv("MONGODB_SERVICE_NAME", "MongoDB").strip() or "MongoDB"
    try:
        # net.exe is broadly available on Windows and does not require PowerShell.
        res = subprocess.run(["net", "start", service_name], check=False, capture_output=True, text=True)
        if getattr(res, "returncode", 0) != 0:
            out = (getattr(res, "stdout", "") or "").strip()
            err = (getattr(res, "stderr", "") or "").strip()
            logger.warning(
                "Failed to start MongoDB service via 'net start %s' (code=%s). %s%s",
                service_name,
                getattr(res, "returncode", None),
                f"stdout={out} " if out else "",
                f"stderr={err}" if err else "",
            )
            # Fallback: sc.exe may return more informative output.
            res2 = subprocess.run(["sc", "start", service_name], check=False, capture_output=True, text=True)
            if getattr(res2, "returncode", 0) != 0:
                out2 = (getattr(res2, "stdout", "") or "").strip()
                err2 = (getattr(res2, "stderr", "") or "").strip()
                logger.warning(
                    "Failed to start MongoDB service via 'sc start %s' (code=%s). %s%s",
                    service_name,
                    getattr(res2, "returncode", None),
                    f"stdout={out2} " if out2 else "",
                    f"stderr={err2}" if err2 else "",
                )
    except Exception:
        # Best-effort only.
        pass

    deadline = time.time() + 30
    while time.time() < deadline:
        if _mongodb_ping(mongodb_uri):
            logger.info("MongoDB connected: %s", _mongodb_target_from_uri(mongodb_uri))
            return True
        time.sleep(1)
    ok = _mongodb_ping(mongodb_uri, timeout_ms=5000)
    if ok:
        logger.info("MongoDB connected: %s", _mongodb_target_from_uri(mongodb_uri))
    return ok


# #region agent log
def _debug_log(location: str, message: str, data: dict, hypothesis_id: str = "", run_id: str = ""):
    """
    Lightweight NDJSON logger for automated debugging.

    NOTE: This function is intentionally minimal and MUST NOT raise.
    """
    try:
        import time
        log_path = Path(__file__).resolve().parent.parent / "debug-34b3b1.log"
        payload = {
            "sessionId": "34b3b1",
            "location": location,
            "message": message,
            "data": data,
            "timestamp": int(time.time() * 1000),
        }
        if hypothesis_id:
            payload["hypothesisId"] = hypothesis_id
        if run_id:
            payload["runId"] = run_id
        with open(log_path, "a", encoding="utf-8") as f:
            f.write(json.dumps(payload, ensure_ascii=False) + "\n")
    except Exception:
        # Never allow logging failures to break the main flow.
        pass
# #endregion

# --- Custom Exception Import ---
from exceptions import OperationAbortedError

# --- MongoDB enhanced photo metadata helpers ---
from mongo_enhanced import (
    mongodb_available,
    upsert_image_base,
    get_enhanced_docs,
    merge_description,
    extract_people,
    extract_taken_at,
    extract_location_name,
    extract_location_geo,
    patch_enhanced,
    set_default_location_time_if_missing,
    upsert_memory_card,
    upsert_story_card,
    upsert_location_card,
    allocate_photo_id,
    allocate_memory_card_id,
    allocate_story_card_id,
    allocate_trip_id,
    delete_memory_card_from_mongo,
    delete_story_card_from_mongo,
    delete_location_card_from_mongo,
    purge_deleted_cards_from_mongo,
    purge_unused_images_from_mongo,
    migrate_img_description_field,
    get_image_id_by_content_hash,
    delete_image_from_mongo,
    list_memory_cards_from_mongo,
    list_story_cards_from_mongo,
    list_location_cards_from_mongo,
    get_memory_card_from_mongo,
    get_story_card_from_mongo,
    get_location_card_from_mongo,
    list_images_from_mongo,
    list_image_search_items_from_mongo,
    get_image_from_mongo,
)


async def _purge_unused_images_and_files_background() -> None:
    orphans = await asyncio.to_thread(purge_unused_images_from_mongo)
    for d in orphans:
        rel = d.get("relative_path") if isinstance(d, dict) else None
        if rel:
            delete_photo_file(str(rel))

# --- Path Configuration ---

# NEW: Define the path to the frontend build directory
# This handles both development (running as script) and production (running as .exe)
if getattr(sys, 'frozen', False):
    # Path when running as a bundled executable (e.g., from PyInstaller)
    # The frontend is expected to be in a 'dist' folder relative to the executable
    application_path = os.path.dirname(sys.executable)
    # This path assumes the backend exe is in `src-tauri` and the UI is in `dist`
    # Adjust if your final build structure is different.
    FRONTEND_DIR = os.path.join(application_path, '..', 'dist') 
else:
    # Path when running as a script (`python main.py`)
    application_path = os.path.dirname(os.path.abspath(__file__))
    FRONTEND_DIR = os.path.join(application_path, '..', 'frontend', 'dist')


def get_app_data_dir():
    """Gets the application data directory, creating it if it doesn't exist."""
    if sys.platform == 'win32':
        appdata_env = os.getenv('APPDATA')
        if not appdata_env:
            raise RuntimeError("APPDATA environment variable is not set on Windows.")
        app_data_path = Path(appdata_env) / 'MemoirsCore'
    else: # For macOS and Linux
        app_data_path = Path.home() / '.config' / 'MemoirsCore'
    app_data_path.mkdir(parents=True, exist_ok=True)
    return app_data_path

# --- Centralized paths for ALL user data ---
APP_DATA_DIR = get_app_data_dir()
ENROLLMENT_FOLDER = APP_DATA_DIR / "Enrollment"
ENCODINGS_FILE = APP_DATA_DIR / "encodings.pickle"
LAST_CONFIG_FILE = APP_DATA_DIR / "last_config.json"
PATH_PRESETS_FILE = APP_DATA_DIR / "path_presets.json"
# New: Centralized folder for all stored photos（应用内固定图库根目录）
PHOTOS_DIR = APP_DATA_DIR / "Photos"
# 图库根目录在开发阶段就已经约定好，不对用户暴露修改入口。
# 后续所有依赖“图库根目录”的逻辑，都应以此常量为准，而不是使用前端传入的路径。

# SQLite database for photo metadata
DB_PATH = APP_DATA_DIR / "memoirs_core.db"
engine = create_engine(
    f"sqlite:///{DB_PATH}",
    connect_args={"check_same_thread": False},
)


class LibraryConfig(BaseModel):
    """
    High-level configuration for a single photo library.

    The user only needs to choose `library_root`. All internal folders
    such as `.MemoirsCore/Organized` and `.MemoirsCore/Database` are
    derived from this root and hidden from the UI.
    """
    library_root: str
    use_internal_organize: bool = True
    enable_backup: bool = False
    backup_path: Optional[str] = None


class Photo(SQLModel, table=True):
    id: Optional[int] = Field(default=None, primary_key=True)
    filename: str
    relative_path: str
    mime_type: str
    filesize: int
    description: Optional[str] = None
    content_hash: Optional[str] = Field(default=None, index=True)  # SHA256 hex，用于添加前查重
    created_at: datetime
    updated_at: datetime


# --- Memory Cards (Home feed) ---
class MemoryCardDB(SQLModel, table=True):
    id: Optional[int] = Field(default=None, primary_key=True)
    title: str = ""
    content: str = ""
    # Store as JSON string for compatibility with SQLite + SQLModel.
    image_paths_json: str = "[]"
    created_at: datetime = Field(default_factory=datetime.utcnow)
    updated_at: datetime = Field(default_factory=datetime.utcnow)


class MemoryCardCreate(BaseModel):
    title: Optional[str] = ""
    content: Optional[str] = ""
    image_paths: Optional[List[str]] = []


class MemoryCardUpdate(BaseModel):
    title: Optional[str] = None
    content: Optional[str] = None
    image_paths: Optional[List[str]] = None


class MemoryCardRead(BaseModel):
    id: int
    title: str
    content: str
    image_paths: List[str]
    created_at: datetime


class StoryArticleDB(SQLModel, table=True):
    id: Optional[int] = Field(default=None, primary_key=True)
    title: str = ""
    content: str = ""
    cover_photo_id: Optional[int] = None
    image_photo_ids_json: str = "[]"
    reading_minutes: int = 1
    created_at: datetime = Field(default_factory=datetime.utcnow)
    updated_at: datetime = Field(default_factory=datetime.utcnow)


class StoryArticleCreate(BaseModel):
    title: Optional[str] = ""
    content: Optional[str] = ""
    cover_photo_id: Optional[int] = None
    image_photo_ids: Optional[List[int]] = []
    reading_minutes: Optional[int] = 1


class StoryArticleRead(BaseModel):
    id: int
    title: str
    content: str
    cover_photo_id: Optional[int]
    image_photo_ids: List[int]
    reading_minutes: int
    created_at: datetime


class TripDB(SQLModel, table=True):
    __tablename__ = "trip"
    id: Optional[int] = Field(default=None, primary_key=True)
    title: str = ""
    created_at: datetime = Field(default_factory=datetime.utcnow)


class CheckInPointDB(SQLModel, table=True):
    __tablename__ = "check_in_point"
    id: Optional[int] = Field(default=None, primary_key=True)
    trip_id: int = Field(foreign_key="trip.id")
    location_name: str = ""
    latitude: float = 0.0
    longitude: float = 0.0
    coordinate_system: str = "GCJ-02"
    note: str = ""
    photo_ids_json: str = "[]"
    time: datetime = Field(default_factory=datetime.utcnow)


# --- Trip / Check-in Models ---
# 请求模型
class CheckInPointCreate(BaseModel):
    location_name: str
    latitude: float
    longitude: float
    coordinate_system: Optional[str] = "GCJ-02"
    # Backwards compatible: old payload used a single photo_id.
    photo_id: Optional[int] = None
    # New payload: a check-in point can carry multiple photos.
    photo_ids: List[int] = []
    note: str = ""
    time: datetime


class TripCreate(BaseModel):
    title: str
    points: List[CheckInPointCreate]


# 响应模型
class CheckInPointRead(BaseModel):
    id: int
    location_name: str
    latitude: float
    longitude: float
    coordinate_system: str
    note: str
    photo_ids: List[int]
    time: datetime


class TripRead(BaseModel):
    id: int
    title: str
    points: List[CheckInPointRead]
    created_at: datetime


def _decode_image_paths(value: str) -> List[str]:
    try:
        data = json.loads(value or "[]")
        if isinstance(data, list):
            return [str(x) for x in data]
    except Exception:
        pass
    return []


def _encode_image_paths(paths: Optional[List[str]]) -> str:
    try:
        return json.dumps([str(x) for x in (paths or [])], ensure_ascii=False)
    except Exception:
        return "[]"


def _decode_photo_ids(value: str) -> List[int]:
    try:
        data = json.loads(value or "[]")
        if isinstance(data, list):
            out: List[int] = []
            for x in data:
                try:
                    v = int(x)
                    if v > 0:
                        out.append(v)
                except (TypeError, ValueError):
                    continue
            return out
    except Exception:
        pass
    return []


def _encode_photo_ids(ids: Optional[List[int]]) -> str:
    try:
        return json.dumps([int(x) for x in (ids or [])], ensure_ascii=False)
    except Exception:
        return "[]"


def _merge_checkin_photo_ids(payload: CheckInPointCreate) -> List[int]:
    """Merge legacy single photo_id with photo_ids; dedupe while preserving order."""
    merged: List[int] = []
    seen: Set[int] = set()
    if payload.photo_id is not None:
        try:
            v = int(payload.photo_id)
            if v > 0 and v not in seen:
                merged.append(v)
                seen.add(v)
        except (TypeError, ValueError):
            pass
    for x in payload.photo_ids or []:
        try:
            v = int(x)
            if v > 0 and v not in seen:
                merged.append(v)
                seen.add(v)
        except (TypeError, ValueError):
            continue
    return merged


def _check_in_point_to_read(row: CheckInPointDB) -> CheckInPointRead:
    if row.id is None:
        raise ValueError("check-in point id missing")
    return CheckInPointRead(
        id=row.id,
        location_name=row.location_name or "",
        latitude=row.latitude,
        longitude=row.longitude,
        coordinate_system=row.coordinate_system or "GCJ-02",
        note=row.note or "",
        photo_ids=_decode_photo_ids(row.photo_ids_json),
        time=row.time,
    )


def _trip_to_read(session: Session, trip_row: TripDB) -> TripRead:
    if trip_row.id is None:
        raise ValueError("trip id missing")
    pts = session.exec(
        select(CheckInPointDB)
        .where(CheckInPointDB.trip_id == trip_row.id)
        .order_by(CheckInPointDB.id)
    ).all()
    return TripRead(
        id=trip_row.id,
        title=trip_row.title or "",
        points=[_check_in_point_to_read(p) for p in pts if p.id is not None],
        created_at=trip_row.created_at,
    )


def init_db() -> None:
    """Create database tables if they don't exist. Ensures content_hash column exists for existing DBs."""
    if not USE_SQLITE:
        return
    SQLModel.metadata.create_all(engine)
    # Migration: add content_hash if table already existed without it (SQLite)
    try:
        with engine.connect() as conn:
            r = conn.execute(sql_text("PRAGMA table_info(photo)"))
            rows = r.fetchall()
            if rows and not any(c[1] == "content_hash" for c in rows):
                conn.execute(sql_text("ALTER TABLE photo ADD COLUMN content_hash VARCHAR(64)"))
                conn.commit()
    except Exception:
        pass


def _photo_by_content_hash(content_hash: str) -> Optional[Photo]:
    """Return existing Photo with this content_hash if any."""
    with get_session() as session:
        return session.exec(select(Photo).where(Photo.content_hash == content_hash)).first()


def get_session() -> Session:
    if not USE_SQLITE:
        raise RuntimeError("SQLite disabled (USE_SQLITE=0).")
    return Session(engine)


# --- Backend Logic Imports ---
# MODIFIED: Import the module itself to access its variables dynamically.
from organizer_logic import (
    process_photos,
    SUPPORTED_EXTENSIONS,
    load_face_encodings,
    find_and_group_photos,
    get_metadata_overview,
    initialize_libraries,
    build_folder_tree,
    get_exif_data,
    get_date_taken,
    get_location,
    recognize_faces,
)
import organizer_logic
from enrollment_logic import update_encodings
try:
    from mongo_bootstrap import bootstrap_mongodb
except Exception:
    bootstrap_mongodb = None

# --- Lifespan Context Manager ---
@asynccontextmanager
async def lifespan(app: FastAPI):
    """Ensure necessary directories exist and libraries are initialized on server startup."""
    global event_loop
    event_loop = asyncio.get_running_loop()
    # One-time initialization of heavy libraries with verbose output.
    initialize_libraries(is_main_process=True)
    
    # Create necessary folders on startup in the persistent location
    ENROLLMENT_FOLDER.mkdir(exist_ok=True)
    PHOTOS_DIR.mkdir(parents=True, exist_ok=True)

    # Initialize database tables
    init_db()

    # Best-effort: auto-start local MongoDB on Windows when bootstrap is enabled.
    # This reduces "connection refused" failures during initial development setup.
    try:
        ok = ensure_mongodb_running_and_ready()
        if not ok:
            logger.warning("MongoDB is not reachable (MONGODB_URI=%s).", os.getenv("MONGODB_URI", "mongodb://127.0.0.1:27017"))
    except Exception:
        logger.exception("MongoDB readiness check failed.")

    # Optional MongoDB bootstrap (collections + indexes).
    if os.getenv("ENABLE_MONGODB_BOOTSTRAP", "0").strip() in {"1", "true", "yes"}:
        if bootstrap_mongodb is None:
            logger.warning("MongoDB bootstrap requested but mongo_bootstrap is unavailable.")
        else:
            try:
                bootstrap_mongodb()
            except Exception as e:
                logger.error(f"MongoDB bootstrap failed: {e}", exc_info=True)
    yield
    # Code here would run on shutdown

# --- Application State ---
# A queue for sending real-time status updates to the frontend (consumed by SSE).
log_queue: "Queue[str]" = Queue()
# The main event loop is captured in the lifespan context and used to safely
# push updates from background worker threads into the async queue.
event_loop = None

# --- Cancellation Events for Aborting Tasks ---
# Use multiprocessing.Event, which can be safely passed to other processes.
cancellation_events = {
    "sorting": multiprocessing.Event(),
    "enrollment": multiprocessing.Event(),
    "find_group": multiprocessing.Event()
}

# --- FastAPI App Initialization ---
app = FastAPI(
    title="Photo Organizer API",
    description="Backend services for the AI Photo Organizer application with SSE.",
    version="2.0.0",
    lifespan=lifespan
)


@app.post("/api/admin/purge-deleted-cards")
async def admin_purge_deleted_cards():
    # Dev helper: purge hard-deleted card docs that were previously soft-deleted.
    if not mongodb_available():
        raise HTTPException(status_code=503, detail="MongoDB is not available.")
    return await asyncio.to_thread(purge_deleted_cards_from_mongo)


@app.post("/api/admin/purge-unused-images")
async def admin_purge_unused_images():
    orphans = await asyncio.to_thread(purge_unused_images_from_mongo)
    # Best-effort: also delete files from disk (Mongo is source of relative_path).
    for d in orphans:
        rel = d.get("relative_path") if isinstance(d, dict) else None
        if rel:
            delete_photo_file(str(rel))
    return {"deleted": len(orphans)}


@app.post("/api/admin/migrate-image-description-field")
async def admin_migrate_image_description_field():
    res = await asyncio.to_thread(migrate_img_description_field)
    return res


@app.post("/api/admin/backfill-face-people")
async def admin_backfill_face_people(
    background_tasks: BackgroundTasks,
    offset: int = 0,
    limit: int = 200,
    mode: str = "balanced",
    force: bool = False,
):
    """
    Backfill face tags into Mongo for a slice of photos.
    - offset/limit paginate Mongo `images` (newest first).
    - force=true will overwrite existing non-empty `img_people`.
    """
    if not mongodb_available():
        raise HTTPException(status_code=503, detail="MongoDB is not available.")

    docs = await asyncio.to_thread(list_images_from_mongo, offset, limit)
    ids: List[int] = []
    for d in docs:
        try:
            pid = int(d.get("img_id"))
            if pid > 0:
                ids.append(pid)
        except Exception:
            continue

    if not ids:
        return {"scheduled": 0}

    background_tasks.add_task(pre_process_face_people, ids, mode=mode, force=force)
    return {"scheduled": len(ids)}

# --- CORS Middleware ---
app.add_middleware(
    CORSMiddleware,
    allow_origins=[],
    allow_origin_regex=r"^(?:https?://(?:localhost|127(?:\.\d{1,3}){3}|10(?:\.\d{1,3}){3}|192\.168(?:\.\d{1,3}){2}|172\.(?:1[6-9]|2\d|3[01])(?:\.\d{1,3}){2})(?::\d+)?|tauri://localhost|https?://tauri\.localhost|capacitor://localhost)$",
    allow_credentials=False,
    allow_private_network=True,
    allow_methods=["*"],
    allow_headers=["*"],
)

# 回忆录 / 博客混合信息流（液态玻璃卡片 Mock 联调）
from memoir_feed import router as memoir_feed_router

app.include_router(memoir_feed_router)

# --- Pydantic Models for API Data Validation ---

# MODIFIED: This model is now flexible enough to handle Standard and Hybrid sort options.
class SortOptions(BaseModel):
    primary_sort: str
    face_mode: Optional[str] = 'balanced'
    maintain_hierarchy: Optional[bool] = True
    # --- Fields for Hybrid Sort ---
    base_sort: Optional[str] = None
    specific_folder_name: Optional[str] = None
    custom_filter: Optional[Dict] = None
    # --- Fields for Standard Location Sort ---
    sub_sort_by_date: Optional[bool] = False


class SortRequest(BaseModel):
    source_folder: str
    destination_folder: str
    sorting_options: SortOptions
    ignore_list: Optional[List[str]] = []
    operation_mode: Optional[str] = 'move' # Add this line, default to 'move'


class SimpleSortRequest(BaseModel):
    """
    Simplified request model for single-library mode.

    注意：出于产品设计，图库根目录在后端是固定的，library_root 仅作为兼容字段保留。
    前端可以通过 primary_sort / face_mode / maintain_hierarchy 控制整理行为。
    """
    # 为了兼容已有前端结构，这个字段保留但在后端被忽略，统一使用固定图库根目录。
    library_root: str
    primary_sort: Optional[str] = "Date"
    face_mode: Optional[str] = "balanced"
    maintain_hierarchy: Optional[bool] = False

# NEW: Model for the 'Find & Group' feature configuration
class FindGroupConfig(BaseModel):
    folderName: str
    years: Optional[List[str]] = []
    months: Optional[List[str]] = []
    locations: Optional[List[str]] = []
    people: Optional[List[str]] = []

# NEW: Model for the 'Find & Group' request
class FindGroupRequest(BaseModel):
    source_folder: str
    destination_folder: str
    find_config: FindGroupConfig
    ignore_list: Optional[List[str]] = []
    # REMOVE: operation_mode is no longer needed here.
    # operation_mode: Optional[str] = 'copy'

class LastConfig(BaseModel):
    # NEW: single-library concept (optional; kept for backwards compatibility)
    library_root: Optional[str] = ""
    source_folder: Optional[str] = ""
    destination_folder: Optional[str] = ""
    sort_method: Optional[str] = "Date"
    face_mode: Optional[str] = "balanced"
    # NEW: keep the UI's file operation mode when saving/loading
    file_operation_mode: Optional[str] = "copy"
    maintain_hierarchy: Optional[bool] = False
    ignored_subfolders: Optional[List[str]] = []
    operation_mode: Optional[str] = "standard" # This is for UI mode, not file op

# NEW: Model for a single person's data in a batch.
class PersonData(BaseModel):
    person_name: str
    image_paths: List[str]

# NEW: Model for batch enrollment request.
class BatchEnrollmentRequest(BaseModel):
    people_to_enroll: List[PersonData]

class PathPreset(BaseModel):
    name: str
    source: str
    destination: str

class OpenFolderRequest(BaseModel):
    folder_path: str

class OpenEnrolledFolderRequest(BaseModel):
    person_name: str

class DeleteEnrolledImagesRequest(BaseModel):
    person_name: str
    filenames: List[str]

class SubfolderRequest(BaseModel):
    path: str
    # ADD THIS: The frontend will send the list of folders to ignore.
    ignore_list: Optional[List[str]] = []

class MetadataOverviewRequest(BaseModel):
    source_folder: str
    ignore_list: Optional[List[str]] = []


class PhotoRead(BaseModel):
    id: int
    filename: str
    description: Optional[str] = None
    url: str
    created_at: datetime
    updated_at: datetime


class PhotoAdvancedRead(BaseModel):
    id: int
    url: str
    person_names: List[str] = []
    location: Optional[str] = None
    latitude: Optional[float] = None
    longitude: Optional[float] = None
    taken_at: Optional[datetime] = None


class PhotoUpdate(BaseModel):
    description: Optional[str] = None


# --- AI Chat (DeepSeek) ---
class AIChatMessage(BaseModel):
    role: str  # "user" | "assistant" | "system"
    content: str


class AIChatRequest(BaseModel):
    messages: List[AIChatMessage]
    person_context: Optional[str] = None  # 可选：当前对话聚焦的人物名，用于增强 prompt
    photo_ids: List[int] = []
    video_ids: List[int] = []
    personality: Optional[str] = "gentle"


class SmartSearchPhoto(BaseModel):
    id: int
    url: str
    description: Optional[str] = None
    person_names: List[str] = []
    location: Optional[str] = None
    taken_at: Optional[datetime] = None


class AIChatResponse(BaseModel):
    content: str
    photos: Optional[List[SmartSearchPhoto]] = None
    video: Optional[Dict[str, Any]] = None


def resolve_library_paths(library_root: str) -> Dict[str, Path]:
    """
    计算单一图库的内部路径。

    注意：出于产品设计，图库根目录是开发阶段就固定好的，不允许用户在前端随意指定。
    这里会忽略传入的 library_root 参数，统一使用应用固定的 PHOTOS_DIR 作为图库根目录。

    Layout (example for PHOTOS_DIR):
        <APP_DATA_DIR>\\Photos\\
          ├── <user folders>...
          └── .MemoirsCore\\
                ├── Database\\
                ├── Organized\\
                ├── Thumbnails\\      (future use)
                └── Backups\\         (future use)
    """
    # 始终以固定图库根目录为准，防止前端随意修改。
    root = PHOTOS_DIR.expanduser().resolve()
    system_dir = root / ".MemoirsCore"

    destination_dir = system_dir / "Organized"
    database_dir = system_dir / "Database"
    thumbnails_dir = system_dir / "Thumbnails"
    backups_dir = system_dir / "Backups"

    # Ensure core folders exist
    destination_dir.mkdir(parents=True, exist_ok=True)
    database_dir.mkdir(parents=True, exist_ok=True)
    thumbnails_dir.mkdir(parents=True, exist_ok=True)
    backups_dir.mkdir(parents=True, exist_ok=True)

    encodings_file = database_dir / "encodings.pickle"

    # #region agent log
    _debug_log("main.py:resolve_library_paths", "encodings path built", {
        "database_dir": str(database_dir),
        "encodings_file_str": str(encodings_file),
        "encodings_file_repr": repr(str(encodings_file)),
        "has_sep_before_encodings": "encodings.pickle" in str(encodings_file) and str(encodings_file).replace("encodings.pickle", "").endswith((os.sep, "/", "\\")),
    }, "H1")
    # #endregion

    return {
        "root": root,
        "system_base": system_dir,
        "source_folder": root,
        "destination_folder": destination_dir,
        "database_dir": database_dir,
        "thumbnails_dir": thumbnails_dir,
        "backups_dir": backups_dir,
        "encodings_file": encodings_file,
        # IMPORTANT: prevent scanning our own internal structures
        "ignore_list": [str(system_dir)],
    }


def _build_photo_path(relative_path: str) -> Path:
    """Resolve a photo path under PHOTOS_DIR and guard against path traversal."""
    base = PHOTOS_DIR.resolve()
    target = (PHOTOS_DIR / relative_path).resolve()
    if not str(target).startswith(str(base)):
        raise HTTPException(status_code=400, detail="Invalid photo path.")
    return target


# 单次上传最大 50MB，用于读入内存并计算哈希
MAX_UPLOAD_SIZE_FOR_HASH = 50 * 1024 * 1024


async def _read_upload_and_hash(upload_file: UploadFile) -> tuple[bytes, str]:
    """Read upload body and compute SHA256. Returns (content, hex_digest). Raises if too large."""
    chunks: List[bytes] = []
    hasher = hashlib.sha256()
    total = 0
    while True:
        chunk = await upload_file.read(1024 * 1024)
        if not chunk:
            break
        total += len(chunk)
        if total > MAX_UPLOAD_SIZE_FOR_HASH:
            raise HTTPException(status_code=413, detail="File too large for upload.")
        hasher.update(chunk)
        chunks.append(chunk)
    content = b"".join(chunks)
    return content, hasher.hexdigest()


def _save_photo_file_from_bytes(content: bytes, original_filename: str) -> tuple[str, str, int]:
    """Write content to PHOTOS_DIR under date/uuid.ext; return (relative_path, stored_filename, filesize)."""
    _, ext = os.path.splitext(original_filename)
    ext = (ext or ".jpg").lower()
    now = datetime.utcnow()
    rel_dir = Path(str(now.year)) / f"{now.month:02d}" / f"{now.day:02d}"
    target_dir = PHOTOS_DIR / rel_dir
    target_dir.mkdir(parents=True, exist_ok=True)
    stored_filename = f"{uuid.uuid4().hex}{ext}"
    absolute_path = target_dir / stored_filename
    absolute_path.write_bytes(content)
    filesize = len(content)
    relative_path = str(rel_dir / stored_filename)
    return relative_path, stored_filename, filesize


async def save_photo_file(upload_file: UploadFile) -> tuple[str, str, int]:
    """Save an uploaded image into PHOTOS_DIR and return (relative_path, stored_filename, filesize)."""
    original_name = upload_file.filename or "upload"
    _, ext = os.path.splitext(original_name)
    ext = ext.lower() or ".jpg"

    now = datetime.utcnow()
    rel_dir = Path(str(now.year)) / f"{now.month:02d}" / f"{now.day:02d}"
    target_dir = PHOTOS_DIR / rel_dir
    target_dir.mkdir(parents=True, exist_ok=True)

    stored_filename = f"{uuid.uuid4().hex}{ext}"
    absolute_path = target_dir / stored_filename

    # 使用分块读取与异步文件写入，避免一次性将整张大图读入内存。
    async with await open_file(absolute_path, "wb") as f:
        while True:
            chunk = await upload_file.read(1024 * 1024)  # 每次读 1MB
            if not chunk:
                break
            await f.write(chunk)

    filesize = absolute_path.stat().st_size
    relative_path = str(rel_dir / stored_filename)
    return relative_path, stored_filename, filesize


def _create_photo_record(
    relative_path: str,
    stored_filename: str,
    filesize: int,
    content_type: str,
    description: Optional[str],
    content_hash: Optional[str] = None,
) -> Photo:
    """Synchronous helper to insert a Photo row into the database."""
    now = datetime.utcnow()
    with get_session() as session:
        photo = Photo(
            filename=stored_filename,
            relative_path=relative_path,
            mime_type=content_type,
            filesize=filesize,
            description=description,
            content_hash=content_hash,
            created_at=now,
            updated_at=now,
        )
        session.add(photo)
        session.commit()
        session.refresh(photo)
        return photo


def delete_photo_file(relative_path: str) -> None:
    """Delete a photo file from disk if it exists."""
    try:
        absolute_path = _build_photo_path(relative_path)
    except HTTPException:
        return
    if absolute_path.exists() and absolute_path.is_file():
        absolute_path.unlink()

# --- Background Task & SSE Logic ---

def update_status_callback(update_data: Dict):
    """Puts a log message into the queue for the client."""
    try:
        payload = json.dumps(update_data)
        # Use the main event loop to enqueue from worker threads in a
        # thread-safe way. If the loop is not yet available, fall back
        # to a direct put (e.g., during early startup).
        if event_loop is not None and event_loop.is_running():
            event_loop.call_soon_threadsafe(log_queue.put_nowait, payload)
        else:
            log_queue.put_nowait(payload)
    except Exception as e:
        print(f"Error adding log to queue: {e}")

async def run_organization_task(config: Dict):
    """The main processing task, wrapped to be run in the background."""
    cancellation_events["sorting"].clear() # Reset event at start
    try:
        # Pass the encodings file path to the logic function.
        # Allow callers to override this (e.g., per-library encodings)
        # while preserving the old behavior as a default.
        config.setdefault("encodings_path", ENCODINGS_FILE)
        config["cancellation_event"] = cancellation_events["sorting"]
        
        # Create an adapter for the callback to match the expected signature
        def callback_adapter(progress: int, message: str, status: str = "running", analytics: Optional[Dict] = None):
            update_data = {
                "progress": progress, 
                "message": message, 
                "status": status,
                "analytics": analytics or {} # Add analytics to the payload
            }
            update_status_callback(update_data)

        # Run the entire blocking function in a separate thread
        await asyncio.to_thread(process_photos, config, callback_adapter)
    except OperationAbortedError:
        abort_message = "Operation aborted by user. Cleaning up..."
        print(f"BACKGROUND TASK: {abort_message}")
        error_update = {"progress": 100, "message": abort_message, "status": "aborted"}
        update_status_callback(error_update)
    except Exception as e:
        error_update = {"progress": 100, "message": f"An error occurred: {e}", "status": "error"}
        update_status_callback(error_update)
        print(f"BACKGROUND TASK ERROR: {e}")

# NEW: Background task runner for the find and group process.
async def run_find_group_task(config: Dict):
    """The find & group task, wrapped to be run in the background."""
    cancellation_events["find_group"].clear()
    target_folder = None
    try:
        config["encodings_path"] = ENCODINGS_FILE
        config["cancellation_event"] = cancellation_events["find_group"]
        
        # Determine the target folder path for potential cleanup
        target_folder_name = config.get("find_config", {}).get('folderName', "Find_Results")
        target_folder = os.path.join(config["destination_folder"], target_folder_name)

        # FIX: The callback adapter now accepts the 'analytics' dictionary.
        def callback_adapter(progress: int, message: str, status: str = "running", analytics: Optional[Dict] = None):
            update_data = {
                "progress": progress, 
                "message": message, 
                "status": status,
                "analytics": analytics or {}
            }
            update_status_callback(update_data)

        # Run the entire blocking function in a separate thread
        await asyncio.to_thread(find_and_group_photos, config, callback_adapter)
    except OperationAbortedError:
        abort_message = "Find & Group aborted by user. Cleaning up..."
        print(f"BACKGROUND TASK: {abort_message}")
        if target_folder and os.path.exists(target_folder):
            shutil.rmtree(target_folder)
            print(f"Cleaned up partially created folder: {target_folder}")
        error_update = {"progress": 100, "message": abort_message, "status": "aborted"}
        update_status_callback(error_update)
    except Exception as e:
        error_update = {"progress": 100, "message": f"An error occurred: {e}", "status": "error"}
        update_status_callback(error_update)
        print(f"BACKGROUND TASK ERROR: {e}")


# NEW: Background task runner for the enrollment process.
async def run_enrollment_task(newly_created_dirs: List[str]):
    """Wrapper to run the face enrollment process and send real-time updates."""
    cancellation_events["enrollment"].clear()
    try:
        def callback_adapter(progress: int, message: str, status: str = "running"):
            # Add a 'source' key to distinguish from sorting logs
            update_data = {"progress": progress, "message": message, "status": status, "source": "enrollment"}
            update_status_callback(update_data)
        
        # Run the entire blocking function in a separate thread
        await asyncio.to_thread(
            update_encodings, 
            ENROLLMENT_FOLDER, 
            ENCODINGS_FILE, 
            cancellation_events["enrollment"], 
            callback_adapter
        )
        # Ensure per-library encodings file exists for the simplified single-library flow.
        try:
            paths = resolve_library_paths(str(PHOTOS_DIR))
            library_encodings_file = paths.get("encodings_file")
            if library_encodings_file:
                library_encodings_file = Path(library_encodings_file)
                library_encodings_file.parent.mkdir(parents=True, exist_ok=True)
                if ENCODINGS_FILE.exists():
                    shutil.copy2(ENCODINGS_FILE, library_encodings_file)
        except Exception as mirror_err:
            print(f"Warning: failed to mirror encodings to library path: {mirror_err}")
    except OperationAbortedError:
        abort_message = "Enrollment aborted by user. Reverting changes..."
        print(f"ENROLLMENT TASK: {abort_message}")
        # Clean up folders created in this session
        for person_dir in newly_created_dirs:
            if os.path.isdir(person_dir):
                try:
                    shutil.rmtree(person_dir)
                    print(f"Successfully removed aborted enrollment folder: {person_dir}")
                except Exception as e:
                    print(f"Error removing directory {person_dir}: {e}")
        
        # FIX: The original `error_update` was not being passed to the callback.
        # This ensures the final "aborted" status is sent to the UI.
        final_update = {"progress": 100, "message": abort_message, "status": "aborted", "source": "enrollment"}
        update_status_callback(final_update)

    except Exception as e:
        error_update = {"progress": 100, "message": f"An error occurred during enrollment: {e}", "status": "error", "source": "enrollment"}
        update_status_callback(error_update)
        print(f"ENROLLMENT TASK ERROR: {e}")

async def log_streamer(request: Request):
    """Yields server-sent events to the client."""
    # Use a local queue to buffer messages for this specific client
    # This prevents race conditions if multiple clients connect.
    client_queue: "Queue[str]" = Queue()

    # Function to copy messages from the global queue to the local one
    async def queue_copier():
        while True:
            message = await log_queue.get()
            await client_queue.put(message)
            log_queue.task_done()

    copier_task = asyncio.create_task(queue_copier())

    try:
        while True:
            # Check if the client has disconnected
            if await request.is_disconnected():
                print("Client disconnected, closing log stream.")
                break
            
            try:
                # Wait for a message from the local queue
                log_message = await asyncio.wait_for(client_queue.get(), timeout=1.0)
                yield f"data: {log_message}\n\n"
                client_queue.task_done()
            except asyncio.TimeoutError:
                # No message, just loop and check for disconnect again
                continue
    except CancelledError:
        print("Log stream cancelled.")
    finally:
        copier_task.cancel()


# ==============================================================================
#  API Endpoints
# ==============================================================================

@app.get("/")
def read_root():
    return {"message": "Welcome to the Photo Organizer API. Please refer to the documentation for available endpoints."}

@app.get("/api/stream-logs")
async def stream_logs(request: Request):
    """Endpoint for the frontend to connect to for real-time log updates."""
    return StreamingResponse(log_streamer(request), media_type="text/event-stream")


import math

_CHINA_PI = math.pi
_CHINA_AXIS = 6378245.0
_CHINA_EE = 0.00669342162296594323


def _out_of_china(lat: float, lng: float) -> bool:
    return not (72.004 <= lng <= 137.8347 and 0.8293 <= lat <= 55.8271)


def _transform_lat(x: float, y: float) -> float:
    ret = (
        -100.0
        + 2.0 * x
        + 3.0 * y
        + 0.2 * y * y
        + 0.1 * x * y
        + 0.2 * math.sqrt(abs(x))
    )
    ret += (20.0 * math.sin(6.0 * x * _CHINA_PI) + 20.0 * math.sin(2.0 * x * _CHINA_PI)) * 2.0 / 3.0
    ret += (20.0 * math.sin(y * _CHINA_PI) + 40.0 * math.sin(y / 3.0 * _CHINA_PI)) * 2.0 / 3.0
    ret += (160.0 * math.sin(y / 12.0 * _CHINA_PI) + 320.0 * math.sin(y * _CHINA_PI / 30.0)) * 2.0 / 3.0
    return ret


def _transform_lng(x: float, y: float) -> float:
    ret = (
        300.0
        + x
        + 2.0 * y
        + 0.1 * x * x
        + 0.1 * x * y
        + 0.1 * math.sqrt(abs(x))
    )
    ret += (20.0 * math.sin(6.0 * x * _CHINA_PI) + 20.0 * math.sin(2.0 * x * _CHINA_PI)) * 2.0 / 3.0
    ret += (20.0 * math.sin(x * _CHINA_PI) + 40.0 * math.sin(x / 3.0 * _CHINA_PI)) * 2.0 / 3.0
    ret += (150.0 * math.sin(x / 12.0 * _CHINA_PI) + 300.0 * math.sin(x / 30.0 * _CHINA_PI)) * 2.0 / 3.0
    return ret


def _wgs84_to_gcj02(lat: float, lng: float) -> tuple[float, float]:
    if _out_of_china(lat, lng):
        return (lat, lng)
    d_lat = _transform_lat(lng - 105.0, lat - 35.0)
    d_lng = _transform_lng(lng - 105.0, lat - 35.0)
    rad_lat = lat / 180.0 * _CHINA_PI
    magic = math.sin(rad_lat)
    magic = 1.0 - _CHINA_EE * magic * magic
    sqrt_magic = math.sqrt(magic)
    d_lat = (d_lat * 180.0) / ((_CHINA_AXIS * (1.0 - _CHINA_EE)) / (magic * sqrt_magic) * _CHINA_PI)
    d_lng = (d_lng * 180.0) / (_CHINA_AXIS / sqrt_magic * math.cos(rad_lat) * _CHINA_PI)
    return (lat + d_lat, lng + d_lng)


def _gcj02_to_wgs84(lat: float, lng: float) -> tuple[float, float]:
    if _out_of_china(lat, lng):
        return (lat, lng)
    g_lat, g_lng = _wgs84_to_gcj02(lat, lng)
    return (lat * 2.0 - g_lat, lng * 2.0 - g_lng)


# Built-in GCJ-02 coordinates for common Chinese cities, scenic spots, and major world cities
# so search & reverse-geocoding always work even without an Amap key or external network.
_BUILTIN_PLACES: List[tuple[str, str, str, float, float]] = [
    ("北京市", "北京 故宫 天安门 王府井 三里屯朝阳", "中国北京 · 首都核心区", 39.908823, 116.397470),
    ("北京天安门", "天安门广场 北京", "北京市东城区东长安街", 39.908722, 116.397499),
    ("北京故宫博物院", "故宫 紫禁城 北京", "北京市东城区景山前街4号", 39.916345, 116.397155),
    ("北京水立方（国家游泳中心）", "水立方 鸟巢 奥林匹克公园 北京", "北京市朝阳区天辰东路11号", 39.991808, 116.390264),
    ("北京鸟巢（国家体育场）", "鸟巢 奥林匹克公园 北京", "北京市朝阳区国家体育场南路1号", 39.992943, 116.396511),
    ("北京颐和园", "颐和园 海淀 北京", "北京市海淀区新建宫门路19号", 39.999982, 116.275544),
    ("北京八达岭长城", "长城 八达岭 延庆 北京", "北京市延庆区G6京藏高速58号出口", 40.359760, 116.016867),
    ("上海市", "上海 外滩 陆家嘴 静安 浦东", "中国上海 · 黄浦区", 31.230416, 121.473701),
    ("上海外滩", "外滩 黄浦江 上海", "上海市黄浦区中山东一路", 31.239666, 121.490599),
    ("上海东方明珠", "东方明珠 陆家嘴 浦东 上海", "上海市浦东新区世纪大道1号", 31.239689, 121.499755),
    ("上海迪士尼度假区", "迪士尼 浦东 上海", "上海市浦东新区川沙新镇", 31.141269, 121.661574),
    ("南京市", "南京 新街口 鼓楼 玄武", "江苏省南京市", 32.060255, 118.796877),
    ("南京玄武湖公园", "玄武湖 南京站 神策门 南京", "江苏省南京市玄武区玄武巷1号", 32.073680, 118.794580),
    ("南京夫子庙", "夫子庙 秦淮河 老门东 南京", "江苏省南京市秦淮区贡院街152号", 32.020960, 118.789080),
    ("南京中山陵", "中山陵 紫金山 钟山 南京", "江苏省南京市玄武区石象路7号", 32.064800, 118.854800),
    ("广州市", "广州 珠江新城 广州塔 天河", "广东省广州市", 23.129112, 113.264385),
    ("广州塔", "小蛮腰 广州塔 海珠 广州", "广东省广州市海珠区阅江西路222号", 23.106470, 113.324520),
    ("深圳市", "深圳 南山 福田 罗湖 深圳湾", "广东省深圳市", 22.543099, 114.057868),
    ("杭州市", "杭州 西湖 钱塘 武林", "浙江省杭州市", 30.274085, 120.155070),
    ("杭州西湖风景区", "西湖 断桥 雷峰塔 杭州", "浙江省杭州市西湖区龙井路1号", 30.242945, 120.148732),
    ("成都市", "成都 春熙路 太古里 锦里 宽窄巷子", "四川省成都市", 30.572269, 104.066541),
    ("重庆市", "重庆 解放碑 洪崖洞 朝天门", "中国重庆", 29.563010, 106.551557),
    ("重庆洪崖洞", "洪崖洞 解放碑 渝中 重庆", "重庆市渝中区嘉陵江滨江路88号", 29.562130, 106.578910),
    ("西安市", "西安 钟楼 大雁塔 兵马俑 城墙", "陕西省西安市", 34.341574, 108.939770),
    ("武汉市", "武汉 黄鹤楼 江汉路 东湖", "湖北省武汉市", 30.593099, 114.305393),
    ("长沙市", "长沙 五一广场 橘子洲 岳麓山", "湖南省长沙市", 28.228209, 112.938814),
    ("苏州市", "苏州 拙政园 平江路 金鸡湖", "江苏省苏州市", 31.298979, 120.585294),
    ("厦门市", "厦门 鼓浪屿 曾厝垵 环岛路", "福建省厦门市", 24.479834, 118.089425),
    ("厦门鼓浪屿", "鼓浪屿 厦门", "福建省厦门市思明区", 24.444590, 118.067220),
    ("青岛市", "青岛 栈桥 五四广场 八大关", "山东省青岛市", 36.067108, 120.382609),
    ("三亚市", "三亚 亚龙湾 天涯海角 海棠湾", "海南省三亚市", 18.252847, 109.511909),
    ("海口市", "海口 海南", "海南省海口市", 20.044002, 110.198293),
    ("丽江市", "丽江 古城 玉龙雪山 束河", "云南省丽江市", 26.855047, 100.227750),
    ("大理市", "大理 洱海 苍山 古城", "云南省大理白族自治州", 25.606486, 100.267638),
    ("昆明市", "昆明 滇池 云南", "云南省昆明市", 25.038900, 102.718300),
    ("哈尔滨市", "哈尔滨 冰雪大世界 中央大街 索菲亚", "黑龙江省哈尔滨市", 45.803775, 126.534967),
    ("沈阳市", "沈阳 故宫", "辽宁省沈阳市", 41.805699, 123.431472),
    ("大连市", "大连 星海广场", "辽宁省大连市", 38.914003, 121.614682),
    ("天津市", "天津 天津之眼 意式风情区", "中国天津", 39.084158, 117.200983),
    ("郑州市", "郑州 河南", "河南省郑州市", 34.746600, 113.625368),
    ("济南市", "济南 趵突泉 大明湖", "山东省济南市", 36.651216, 117.120098),
    ("合肥市", "合肥 安徽", "安徽省合肥市", 31.820587, 117.227239),
    ("南昌市", "南昌 滕王阁 江西", "江西省南昌市", 28.682892, 115.858198),
    ("福州市", "福州 三坊七巷 福建", "福建省福州市", 26.074508, 119.296494),
    ("南宁市", "南宁 广西", "广西壮族自治区南宁市", 22.817002, 108.366543),
    ("桂林市", "桂林 阳朔 漓江 象鼻山", "广西壮族自治区桂林市", 25.273566, 110.290195),
    ("贵阳市", "贵阳 贵州", "贵州省贵阳市", 26.647661, 106.630154),
    ("太原市", "太原 山西", "山西省太原市", 37.870590, 112.548879),
    ("石家庄市", "石家庄 河北", "河北省石家庄市", 38.042307, 114.514860),
    ("兰州市", "兰州 中山桥 甘肃", "甘肃省兰州市", 36.061089, 103.834303),
    ("西宁市", "西宁 青海", "青海省西宁市", 36.617144, 101.778223),
    ("银川市", "银川 宁夏", "宁夏回族自治区银川市", 38.487194, 106.230909),
    ("乌鲁木齐市", "乌鲁木齐 新疆 天山", "新疆维吾尔自治区乌鲁木齐市", 43.825592, 87.616848),
    ("拉萨市", "拉萨 布达拉宫 西藏", "西藏自治区拉萨市", 29.654890, 91.172110),
    ("呼和浩特市", "呼和浩特 内蒙古", "内蒙古自治区呼和浩特市", 40.842585, 111.749181),
    ("长春市", "长春 吉林", "吉林省长春市", 43.817072, 125.323544),
    ("香港特别行政区", "香港 维多利亚港 尖沙咀 中环", "中国香港", 22.319304, 114.169361),
    ("澳门特别行政区", "澳门 大三巴 氹仔", "中国澳门", 22.198745, 113.543873),
    ("台北市", "台北 101 淡水", "中国台湾台北市", 25.032969, 121.565418),
    ("珠海市", "珠海 长隆 情侣路", "广东省珠海市", 22.270715, 113.576726),
    ("无锡市", "无锡 太湖 灵山", "江苏省无锡市", 31.491169, 120.311910),
    ("扬州市", "扬州 瘦西湖", "江苏省扬州市", 32.394210, 119.412966),
    ("宁波市", "宁波 浙江", "浙江省宁波市", 29.868336, 121.543990),
    ("张家界市", "张家界 天门山 武陵源", "湖南省张家界市", 29.117096, 110.479191),
    ("黄山风景区", "黄山 迎客松 安徽", "安徽省黄山市黄山区", 30.132900, 118.174800),
    ("九寨沟风景区", "九寨沟 阿坝 四川", "四川省阿坝藏族羌族自治州九寨沟县", 33.260040, 103.918600),
    ("秦皇岛市", "秦皇岛 北戴河 阿那亚 山海关", "河北省秦皇岛市", 39.935377, 119.600492),
    ("东京", "日本 东京 涩谷 新宿 浅草", "日本东京都", 35.676192, 139.650311),
    ("京都", "日本 京都 清水寺 岚山", "日本京都府", 35.011564, 135.768149),
    ("首尔", "韩国 首尔 明洞 弘大", "韩国首尔", 37.566535, 126.977969),
    ("新加坡", "新加坡 滨海湾 圣淘沙", "新加坡", 1.352083, 103.819836),
    ("曼谷", "泰国 曼谷", "泰国曼谷", 13.756331, 100.501765),
    ("巴黎", "法国 巴黎 埃菲尔铁塔 卢浮宫", "法国巴黎", 48.856614, 2.352222),
    ("伦敦", "英国 伦敦", "英国伦敦", 51.507351, -0.127758),
    ("纽约", "美国 纽约 曼哈顿", "美国纽约", 40.712775, -74.005973),
    ("悉尼", "澳大利亚 悉尼 悉尼歌剧院", "澳大利亚悉尼", -33.868820, 151.209296),
]


def _builtin_poi_search(keyword: str, limit: int = 8) -> List[dict]:
    q = re.sub(r"\s+", "", keyword.strip().lower())
    if not q:
        return []
    scored: List[tuple[int, dict]] = []
    for name, aliases, address, lat, lng in _BUILTIN_PLACES:
        n_low = name.lower()
        a_low = aliases.lower()
        addr_low = address.lower()
        score = 0
        if q == n_low or q == n_low.rstrip("市"):
            score = 100
        elif n_low.startswith(q):
            score = 85
        elif q in n_low:
            score = 75
        elif any(tok == q for tok in a_low.split()):
            score = 70
        elif q in a_low:
            score = 55
        elif q in addr_low:
            score = 40
        if score > 0:
            scored.append((
                score,
                {
                    "name": name,
                    "location": f"{lng:.6f},{lat:.6f}",
                    "address": address,
                },
            ))
    scored.sort(key=lambda item: (-item[0], len(item[1]["name"])))
    return [item[1] for item in scored[:limit]]


def _nearest_builtin_place(lat: float, lng: float) -> Optional[str]:
    best_name: Optional[str] = None
    best_dist = float("inf")
    for name, _, _, plat, plng in _BUILTIN_PLACES:
        dlat = (lat - plat) * 111.0
        dlng = (lng - plng) * 111.0 * max(0.2, math.cos(math.radians(lat)))
        dist = math.hypot(dlat, dlng)
        if dist < best_dist:
            best_dist = dist
            best_name = name
    if best_name is None or best_dist > 120.0:
        return None
    if best_dist <= 18.0:
        return best_name
    return f"{best_name}附近"


def _format_nominatim_name(payload: dict) -> str:
    addr = payload.get("address") if isinstance(payload.get("address"), dict) else {}
    poi = str(payload.get("name") or "").strip()
    city = str(
        addr.get("city")
        or addr.get("town")
        or addr.get("municipality")
        or addr.get("state_district")
        or addr.get("state")
        or ""
    ).strip()
    district = str(
        addr.get("city_district")
        or addr.get("district")
        or addr.get("county")
        or addr.get("suburb")
        or ""
    ).strip()
    road = str(addr.get("road") or addr.get("neighbourhood") or "").strip()
    parts: List[str] = []
    for part in (city, district, poi or road):
        if part and part not in parts and (not parts or part not in parts[0]):
            parts.append(part)
    if parts:
        return " · ".join(parts[:3])
    display = str(payload.get("display_name") or "").strip()
    if display:
        return display.split(",")[0].strip()
    return ""


async def _search_places(keyword: str, limit: int = 8) -> List[dict]:
    cleaned_q = keyword.strip()
    if not cleaned_q:
        return []
    results: List[dict] = []
    seen_names: set[str] = set()

    def _add_item(name: str, location: str, address: str) -> None:
        key = name.strip()
        if not key or not location or key in seen_names:
            return
        seen_names.add(key)
        results.append({"name": key, "location": location, "address": address})

    if AMAP_WEB_KEY:
        try:
            async with httpx.AsyncClient(timeout=8.0) as client:
                response = await client.get(
                    f"{AMAP_BASE_URL}/place/text",
                    params={
                        "keywords": cleaned_q,
                        "key": AMAP_WEB_KEY,
                        "offset": limit,
                        "page": 1,
                        "extensions": "base",
                    },
                )
            if response.status_code == 200:
                data = response.json()
                if data.get("status") == "1":
                    for p in data.get("pois", []):
                        if isinstance(p, dict):
                            _add_item(
                                str(p.get("name") or ""),
                                str(p.get("location") or ""),
                                str(p.get("address") or ""),
                            )
        except Exception as exc:
            logger.debug("Amap place search fallback: %s", exc)

    if len(results) < limit:
        for item in _builtin_poi_search(cleaned_q, limit=limit):
            _add_item(item["name"], item["location"], item["address"])

    if len(results) < limit:
        try:
            async with httpx.AsyncClient(
                timeout=4.5,
                headers={"User-Agent": "MemoirsCore/1.0 (https://github.com/memoirscore)"},
            ) as client:
                resp = await client.get(
                    "https://nominatim.openstreetmap.org/search",
                    params={
                        "q": cleaned_q,
                        "format": "jsonv2",
                        "accept-language": "zh-CN,zh,en",
                        "limit": limit,
                        "addressdetails": 1,
                    },
                )
            if resp.status_code == 200:
                rows = resp.json()
                if isinstance(rows, list):
                    for row in rows:
                        if not isinstance(row, dict):
                            continue
                        try:
                            wlat = float(row["lat"])
                            wlng = float(row["lon"])
                        except (KeyError, TypeError, ValueError):
                            continue
                        glat, glng = _wgs84_to_gcj02(wlat, wlng)
                        raw_name = str(row.get("name") or "").strip()
                        display_name = str(row.get("display_name") or "").strip()
                        if not raw_name and display_name:
                            raw_name = display_name.split(",")[0].strip()
                        addr_parts = [p.strip() for p in display_name.split(",") if p.strip()]
                        address = " · ".join(addr_parts[1:4]) if len(addr_parts) > 1 else display_name
                        _add_item(raw_name, f"{glng:.6f},{glat:.6f}", address)
        except Exception as exc:
            logger.debug("Nominatim search fallback failed: %s", exc)

    return results[:limit]


# NOTE:
# 404 root cause found: routes existed, but some runtimes/proxies prepend `/api`
# while others do not. To avoid prefix mismatch (`/api/maps/*` vs `/maps/*`),
# expose both paths during migration.
@app.get("/api/maps/regeo")
@app.get("/maps/regeo")
async def maps_regeo(lat: float, lng: float):
    """Reverse geocode proxy: GCJ-02 coordinate -> readable place name."""
    if AMAP_WEB_KEY:
        try:
            async with httpx.AsyncClient(timeout=8.0) as client:
                response = await client.get(
                    f"{AMAP_BASE_URL}/geocode/regeo",
                    params={
                        "location": f"{lng},{lat}",
                        "key": AMAP_WEB_KEY,
                        "extensions": "all",
                    },
                )
            if response.status_code == 200:
                data = response.json()
                if data.get("status") == "1":
                    regeo = data.get("regeocode") or {}
                    pois = regeo.get("pois") or []
                    if isinstance(pois, list) and pois:
                        first = pois[0] if isinstance(pois[0], dict) else {}
                        name = (first.get("name") or "").strip()
                        if name:
                            return {"name": name}
                    formatted = (regeo.get("formatted_address") or "").strip()
                    if formatted:
                        return {"name": formatted}
        except Exception as exc:
            logger.debug("Amap regeo fallback: %s", exc)

    wlat, wlng = _gcj02_to_wgs84(lat, lng)
    try:
        async with httpx.AsyncClient(
            timeout=4.5,
            headers={"User-Agent": "MemoirsCore/1.0 (https://github.com/memoirscore)"},
        ) as client:
            resp = await client.get(
                "https://nominatim.openstreetmap.org/reverse",
                params={
                    "lat": f"{wlat:.6f}",
                    "lon": f"{wlng:.6f}",
                    "format": "jsonv2",
                    "accept-language": "zh-CN,zh,en",
                    "zoom": 16,
                    "addressdetails": 1,
                },
            )
        if resp.status_code == 200:
            name = _format_nominatim_name(resp.json() or {})
            if name:
                return {"name": name}
    except Exception as exc:
        logger.debug("Nominatim regeo fallback failed: %s", exc)

    builtin = _nearest_builtin_place(lat, lng)
    return {"name": builtin or "未知地点"}


@app.get("/api/maps/pois")
@app.get("/maps/pois")
async def maps_pois(keyword: str = Query(..., min_length=1)):
    """POI keyword search proxy with built-in Chinese cities and Nominatim fallback."""
    pois = await _search_places(keyword, limit=10)
    return {"pois": pois}


@app.get("/api/maps/inputtips")
@app.get("/maps/inputtips")
async def get_input_tips(keywords: str = Query(..., min_length=1)):
    """地址输入提示：优先高德 InputTips，缺少 Key 时自动降级到本地城市与 Nominatim 检索。"""
    if AMAP_WEB_KEY:
        try:
            async with httpx.AsyncClient(timeout=8.0) as client:
                response = await client.get(
                    f"{AMAP_BASE_URL}/assistant/inputtips",
                    params={
                        "keywords": keywords.strip(),
                        "key": AMAP_WEB_KEY,
                        "datatype": "all",
                    },
                )
                data = response.json()
                if data.get("status") == "1":
                    tips = [
                        {
                            "name": t.get("name", ""),
                            "location": t.get("location", ""),
                            "district": t.get("district", ""),
                        }
                        for t in data.get("tips", [])
                        if isinstance(t, dict) and len(t.get("location", "") or "") > 0
                    ]
                    if tips:
                        return {"tips": tips}
        except Exception as exc:
            logger.debug("Amap inputtips fallback: %s", exc)

    pois = await _search_places(keywords, limit=8)
    return {
        "tips": [
            {
                "name": p.get("name", ""),
                "location": p.get("location", ""),
                "district": p.get("address", ""),
            }
            for p in pois
        ]
    }


@app.post("/api/list-subfolders")
async def list_subfolders(request: SubfolderRequest):
    """
    MODIFIED: Lists subdirectories as a hierarchical tree and dynamically counts 
    files and folders, respecting an ignore list of full paths.
    """
    source_path = request.path
    # The ignore list now contains full paths.
    ignore_set = set(request.ignore_list or [])

    if not source_path or not os.path.isdir(source_path):
        raise HTTPException(status_code=404, detail="Source path is not a valid directory.")
    try:
        # Build the hierarchical tree structure for the UI.
        folder_tree = build_folder_tree(source_path)
        
        file_count = 0
        folder_count = 0
        
        # CORRECTED LOGIC: Walk the entire directory tree to accurately count items.
        # This now matches the behavior of the core processing logic.
        for dirpath, dirnames, filenames in os.walk(source_path):
            # Count folders that are NOT in the ignore list.
            # We check this by iterating through the children of the current dirpath.
            for d in dirnames:
                if os.path.join(dirpath, d) not in ignore_set:
                    folder_count += 1

            # If the current directory itself is ignored, skip counting its files,
            # but allow os.walk to continue into its subdirectories (like 'B' inside 'A').
            if dirpath in ignore_set:
                continue
            
            # If the directory is not ignored, count its supported files.
            file_count += len([f for f in filenames if f.lower().endswith(SUPPORTED_EXTENSIONS)])

        return {
            "subfolders": folder_tree, # Return the tree structure
            "stats": {
                "folder_count": folder_count,
                "file_count": file_count
            }
        }
    except Exception as e:
        raise HTTPException(status_code=500, detail=f"Failed to read directory contents: {str(e)}")

@app.post("/api/start-sorting")
async def start_sorting_endpoint(request: SortRequest, background_tasks: BackgroundTasks):
    """Starts the photo organization process in the background."""
    config = {
        "source_folder": request.source_folder,
        "destination_folder": request.destination_folder,
        "sorting_options": request.sorting_options.dict(),
        "ignore_list": request.ignore_list or [],
        "operation_mode": request.operation_mode
    }
    background_tasks.add_task(run_organization_task, config)
    return {"message": "Organization process started successfully."}


@app.post("/api/start-sorting-simplified")
async def start_sorting_simplified_endpoint(
    request: SimpleSortRequest,
    background_tasks: BackgroundTasks
):
    """
    Starts the photo organization process using a single `library_root`.

    - Source folder: 固定图库根目录本身（后端常量 PHOTOS_DIR）
    - Destination folder: `<PHOTOS_DIR>/.MemoirsCore/Organized`
    - Internal system folders (Database/Thumbnails/Backups) live under `.MemoirsCore`
    - `.MemoirsCore` is automatically added to the ignore list to avoid recursion
    """
    # 忽略前端传入的 library_root，统一使用固定图库根目录
    paths = resolve_library_paths(str(PHOTOS_DIR))

    # 从请求中读取排序与人脸识别相关配置，带有向后兼容的默认值。
    primary_sort = (request.primary_sort or "Date").strip()
    face_mode = (request.face_mode or "balanced").strip()
    maintain_hierarchy = request.maintain_hierarchy if request.maintain_hierarchy is not None else False

    config = {
        "source_folder": str(paths["source_folder"]),
        "destination_folder": str(paths["destination_folder"]),
        # Default sorting behavior，可由前端传入的参数覆盖。
        "sorting_options": {
            "primary_sort": primary_sort,
            "face_mode": face_mode,
            "maintain_hierarchy": maintain_hierarchy,
            "base_sort": None,
            "specific_folder_name": None,
            "custom_filter": None,
            "sub_sort_by_date": False,
        },
        "ignore_list": paths["ignore_list"],
        # In simplified mode we strongly prefer non-destructive operations.
        "operation_mode": "copy",
        # NOTE: We intentionally do NOT override `encodings_path` here.
        # `run_organization_task` will fall back to the global ENCODINGS_FILE,
        # which is also where the enrollment task writes. This avoids
        # mismatches between different encodings paths.
    }

    # #region agent log
    # At this point we intentionally do not force an encodings_path.
    # Log what will be used by default (global ENCODINGS_FILE).
    _debug_log("main.py:start_sorting_simplified", "config before add_task", {
        "encodings_path": str(config.get("encodings_path", ENCODINGS_FILE)),
        "encodings_path_repr": repr(str(config.get("encodings_path", ENCODINGS_FILE))),
    }, "H2")
    # #endregion

    background_tasks.add_task(run_organization_task, config)
    return {
        "message": "Organization process started successfully inside .MemoirsCore/Organized.",
        "library_root": str(paths["root"]),
        "destination_folder": str(paths["destination_folder"]),
    }


# NEW: Endpoint to start the 'Find & Group' process
@app.post("/api/start-find-group")
async def start_find_group_endpoint(request: FindGroupRequest, background_tasks: BackgroundTasks):
    """Starts the 'Find & Group' process in the background."""
    config = {
        "source_folder": request.source_folder,
        "destination_folder": request.destination_folder,
        "find_config": request.find_config.dict(),
        "ignore_list": request.ignore_list or [],
        # REMOVE: No longer passing operation_mode from here.
    }
    background_tasks.add_task(run_find_group_task, config)
    return {"message": "Find & Group process started successfully."}


@app.post("/api/metadata-overview")
async def get_metadata_overview_endpoint(request: MetadataOverviewRequest):
    """Scans the source folder to return all available filter criteria."""
    if not request.source_folder or not os.path.isdir(request.source_folder):
        raise HTTPException(status_code=400, detail="Source path is not a valid directory.")
    
    from organizer_logic import get_metadata_overview as get_metadata_logic

    try:
        locations, date_info, people = get_metadata_logic(
            request.source_folder, 
            request.ignore_list,
            ENCODINGS_FILE
        )
        
        return {
            "locations": locations,
            "dates": date_info, # MODIFIED: from "years" to "dates"
            "people": people
        }
    except Exception as e:
        logging.error(f"Error during metadata scan: {e}", exc_info=True)
        raise HTTPException(status_code=500, detail=f"An unexpected error occurred during metadata scan: {str(e)}")


# ==============================================================================
#  Photo CRUD Endpoints
# ==============================================================================

@app.post("/api/photos")
async def create_photo(
    background_tasks: BackgroundTasks,
    file: UploadFile = File(...),
    description: Optional[str] = Form(None),
):
    """Upload a new photo. Uses content hash to skip duplicates (returns duplicate info if already present)."""
    if not file.content_type or not file.content_type.startswith("image/"):
        raise HTTPException(status_code=400, detail="Only image uploads are supported.")

    if not USE_SQLITE:
        content, content_hash = await _read_upload_and_hash(file)
        original_filename = (file.filename or "").strip() or "upload"

        existing_id = await asyncio.to_thread(get_image_id_by_content_hash, content_hash)
        if existing_id is not None:
            return {
                "duplicate": True,
                "existing_id": existing_id,
                "message": "Photo already in library (duplicate content).",
            }

        relative_path, stored_filename, filesize = _save_photo_file_from_bytes(
            content, original_filename
        )
        now = datetime.utcnow()
        img_id = await asyncio.to_thread(allocate_photo_id)
        await asyncio.to_thread(
            upsert_image_base,
            img_id=img_id,
            filename=stored_filename,
            relative_path=relative_path,
            mime_type=file.content_type,
            filesize=filesize,
            created_at=now,
            updated_at=now,
            content_hash=content_hash,
        )

        # Optional: user-provided description (rare; AI may overwrite later).
        if description is not None and description.strip():
            await asyncio.to_thread(
                patch_enhanced,
                img_id=int(img_id),
                base_photo={
                    "filename": stored_filename,
                    "relative_path": relative_path,
                    "mime_type": file.content_type,
                    "filesize": filesize,
                    "created_at": now,
                    "updated_at": now,
                    "description": None,
                },
                patch={"description": description.strip()},
            )

        background_tasks.add_task(pre_process_vision_descriptions, [int(img_id)])
        background_tasks.add_task(pre_process_face_people, [int(img_id)])

        return {
            "duplicate": False,
            "photo": PhotoRead(
                id=int(img_id),
                filename=stored_filename,
                description=None,
                url=f"/api/photos/{img_id}/file",
                created_at=now,
                updated_at=now,
            ),
        }

    content, content_hash = await _read_upload_and_hash(file)
    existing = _photo_by_content_hash(content_hash)
    if existing:
        # Ensure mongo base document exists for duplicates too.
        if existing.id is not None:
            await asyncio.to_thread(
                upsert_image_base,
                img_id=int(existing.id),
                filename=existing.filename,
                relative_path=existing.relative_path,
                mime_type=existing.mime_type,
                filesize=existing.filesize,
                created_at=existing.created_at,
                updated_at=existing.updated_at,
            )
        return {
            "duplicate": True,
            "existing_id": existing.id,
            "message": "Photo already in library (duplicate content).",
        }

    relative_path, stored_filename, filesize = _save_photo_file_from_bytes(
        content, file.filename or "upload"
    )
    photo = await run_in_threadpool(
        _create_photo_record,
        relative_path,
        stored_filename,
        filesize,
        file.content_type,
        description,
        content_hash,
    )

    if photo.id is not None:
        await asyncio.to_thread(
            upsert_image_base,
            img_id=int(photo.id),
            filename=photo.filename,
            relative_path=photo.relative_path,
            mime_type=photo.mime_type,
            filesize=photo.filesize,
            created_at=photo.created_at,
            updated_at=photo.updated_at,
        )

        # Vision pre-process (AI description) + Mongo sync
        background_tasks.add_task(pre_process_vision_descriptions, [int(photo.id)])

    return {
        "duplicate": False,
        "photo": PhotoRead(
            id=photo.id,
            filename=photo.filename,
            description=photo.description,
            url=f"/api/photos/{photo.id}/file",
            created_at=photo.created_at,
            updated_at=photo.updated_at,
        ),
    }


@app.post("/api/photos/batch")
async def create_photos_batch(
    background_tasks: BackgroundTasks,
    files: List[UploadFile] = File(...),
    description: Optional[str] = Form(None),
):
    """Batch upload: add only non-duplicate photos by content hash; return added list and duplicate list."""
    added: List[dict] = []
    duplicates: List[dict] = []
    new_photo_ids: List[int] = []

    if not USE_SQLITE:
        for upload_file in files:
            original_filename = (upload_file.filename or "").strip() or "upload"
            if not upload_file.content_type or not upload_file.content_type.startswith("image/"):
                duplicates.append(
                    {
                        "id": None,
                        "original_filename": original_filename,
                        "reason": "not an image",
                    }
                )
                continue
            try:
                content, content_hash = await _read_upload_and_hash(upload_file)
            except HTTPException:
                duplicates.append(
                    {
                        "id": None,
                        "original_filename": original_filename,
                        "reason": "file too large",
                    }
                )
                continue

            existing_id = await asyncio.to_thread(
                get_image_id_by_content_hash, content_hash
            )
            if existing_id is not None:
                duplicates.append(
                    {
                        "id": int(existing_id),
                        "original_filename": original_filename,
                        "reason": "duplicate",
                    }
                )
                continue

            relative_path, stored_filename, filesize = _save_photo_file_from_bytes(
                content, original_filename
            )
            now = datetime.utcnow()
            img_id = await asyncio.to_thread(allocate_photo_id)
            await asyncio.to_thread(
                upsert_image_base,
                img_id=int(img_id),
                filename=stored_filename,
                relative_path=relative_path,
                mime_type=upload_file.content_type,
                filesize=filesize,
                created_at=now,
                updated_at=now,
                content_hash=content_hash,
            )

            if description is not None and description.strip():
                await asyncio.to_thread(
                    patch_enhanced,
                    img_id=int(img_id),
                    base_photo={
                        "filename": stored_filename,
                        "relative_path": relative_path,
                        "mime_type": upload_file.content_type,
                        "filesize": filesize,
                        "created_at": now,
                        "updated_at": now,
                        "description": None,
                    },
                    patch={"description": description.strip()},
                )

            new_photo_ids.append(int(img_id))
            added.append(
                {
                    "id": int(img_id),
                    "filename": stored_filename,
                    "original_filename": original_filename,
                    "description": (description.strip() if (description is not None and description.strip()) else None),
                    "url": f"/api/photos/{img_id}/file",
                    "created_at": now.isoformat(),
                    "updated_at": now.isoformat(),
                }
            )

        if new_photo_ids:
            background_tasks.add_task(pre_process_vision_descriptions, new_photo_ids)
            background_tasks.add_task(pre_process_face_people, new_photo_ids)

        return {"added": added, "duplicates": duplicates}

    for upload_file in files:
        original_filename = (upload_file.filename or "").strip() or "upload"
        if not upload_file.content_type or not upload_file.content_type.startswith("image/"):
            duplicates.append(
                {
                    "id": None,
                    "original_filename": original_filename,
                    "reason": "not an image",
                }
            )
            continue
        try:
            content, content_hash = await _read_upload_and_hash(upload_file)
        except HTTPException:
            duplicates.append(
                {
                    "id": None,
                    "original_filename": original_filename,
                    "reason": "file too large",
                }
            )
            continue

        existing = _photo_by_content_hash(content_hash)
        if existing:
            # Ensure mongo base document exists for duplicates too.
            if existing.id is not None:
                await asyncio.to_thread(
                    upsert_image_base,
                    img_id=int(existing.id),
                    filename=existing.filename,
                    relative_path=existing.relative_path,
                    mime_type=existing.mime_type,
                    filesize=existing.filesize,
                    created_at=existing.created_at,
                    updated_at=existing.updated_at,
                )
            duplicates.append(
                {
                    "id": int(existing.id) if existing.id is not None else None,
                    "original_filename": original_filename,
                    "reason": "duplicate",
                }
            )
            continue

        relative_path, stored_filename, filesize = _save_photo_file_from_bytes(
            content, original_filename
        )
        photo = await run_in_threadpool(
            _create_photo_record,
            relative_path,
            stored_filename,
            filesize,
            upload_file.content_type,
            description,
            content_hash,
        )

        if photo.id is not None:
            await asyncio.to_thread(
                upsert_image_base,
                img_id=int(photo.id),
                filename=photo.filename,
                relative_path=photo.relative_path,
                mime_type=photo.mime_type,
                filesize=photo.filesize,
                created_at=photo.created_at,
                updated_at=photo.updated_at,
            )

        if photo.id is not None:
            new_photo_ids.append(int(photo.id))
        added.append(
            {
                "id": photo.id,
                "filename": photo.filename,
                "original_filename": original_filename,
                "description": photo.description,
                "url": f"/api/photos/{photo.id}/file",
                "created_at": photo.created_at.isoformat(),
                "updated_at": photo.updated_at.isoformat(),
            }
        )

    # 上传成功后，后台静默预处理：生成 AI 视觉描述并写入同级 .json
    if new_photo_ids:
        background_tasks.add_task(pre_process_vision_descriptions, new_photo_ids)

    return {"added": added, "duplicates": duplicates}


@app.post("/api/covers")
async def upload_cover(
    background_tasks: BackgroundTasks,
    file: UploadFile = File(...),
):
    """
    Upload a cover image.

    Note: This is a lightweight placeholder endpoint used by the story editor.
    After upload succeeds, we trigger a background enhancement task. The task is
    non-blocking and must not interfere with the user's publish flow.
    """
    if not file.content_type or not file.content_type.startswith("image/"):
        raise HTTPException(status_code=400, detail="Only image uploads are supported.")

    if not USE_SQLITE:
        original_filename = (file.filename or "").strip() or "cover"
        content, content_hash = await _read_upload_and_hash(file)

        existing_id = await asyncio.to_thread(get_image_id_by_content_hash, content_hash)
        if existing_id is not None:
            # Fill filename from mongo (optional) for response compatibility.
            doc = await asyncio.to_thread(get_image_from_mongo, int(existing_id))
            return {
                "cover": {
                    "id": int(existing_id),
                    "filename": str(doc.get("filename") or "") if isinstance(doc, dict) else "",
                    "original_filename": original_filename,
                    "url": f"/api/photos/{int(existing_id)}/file",
                }
            }

        relative_path, stored_filename, filesize = _save_photo_file_from_bytes(
            content, original_filename
        )
        now = datetime.utcnow()
        img_id = await asyncio.to_thread(allocate_photo_id)
        await asyncio.to_thread(
            upsert_image_base,
            img_id=int(img_id),
            filename=stored_filename,
            relative_path=relative_path,
            mime_type=file.content_type,
            filesize=filesize,
            created_at=now,
            updated_at=now,
            content_hash=content_hash,
        )

        background_tasks.add_task(pre_process_vision_descriptions, [int(img_id)])
        background_tasks.add_task(pre_process_face_people, [int(img_id)])

        return {
            "cover": {
                "id": int(img_id),
                "filename": stored_filename,
                "original_filename": original_filename,
                "url": f"/api/photos/{int(img_id)}/file",
            }
        }

    original_filename = (file.filename or "").strip() or "cover"
    content, content_hash = await _read_upload_and_hash(file)

    relative_path, stored_filename, filesize = _save_photo_file_from_bytes(
        content, original_filename
    )
    photo = await run_in_threadpool(
        _create_photo_record,
        relative_path,
        stored_filename,
        filesize,
        file.content_type,
        "cover",
        content_hash,
    )

    if photo.id is not None:
        await asyncio.to_thread(
            upsert_image_base,
            img_id=int(photo.id),
            filename=photo.filename,
            relative_path=photo.relative_path,
            mime_type=photo.mime_type,
            filesize=photo.filesize,
            created_at=photo.created_at,
            updated_at=photo.updated_at,
        )

    if photo.id is not None:
        background_tasks.add_task(enhance_cover_image, int(photo.id))

    return {
        "cover": {
            "id": photo.id,
            "filename": photo.filename,
            "original_filename": original_filename,
            "url": f"/api/photos/{photo.id}/file",
        }
    }


# ==============================================================================
# Memory Cards API
# ==============================================================================

@app.get("/api/memory-cards", response_model=List[MemoryCardRead])
async def list_memory_cards(request: Request):
    # Mongo-first: card meta (including image references) should come from Mongo.
    if mongodb_available():
        docs = await asyncio.to_thread(list_memory_cards_from_mongo)
        if docs:
            base = str(request.base_url).rstrip('/')
            out: List[MemoryCardRead] = []
            for d in docs:
                try:
                    cid = int(d.get("card_id"))
                except Exception:
                    continue

                image_ids = d.get("image_ids") or []
                image_paths: List[str] = []
                if isinstance(image_ids, list):
                    for x in image_ids:
                        final = str(x).strip()
                        if not final:
                            continue
                        if final.isdigit():
                            image_paths.append(
                                f"{base}/api/photos/{final}/file"
                            )
                        else:
                            image_paths.append(final)
                out.append(
                    MemoryCardRead(
                        id=cid,
                        title=(d.get("title") or "").strip(),
                        content=(d.get("content") or "").strip(),
                        image_paths=image_paths,
                        created_at=d.get("created_at"),
                    )
                )
            return out

        if MONGODB_ONLY_READS:
            # Mongo 可用但没有数据：强制不回退 SQLite。
            return []

    # Fallback to SQLite (legacy / migration).
    with get_session() as session:
        rows = session.exec(select(MemoryCardDB).order_by(MemoryCardDB.id.desc())).all()
        result: List[MemoryCardRead] = []
        for r in rows:
            if r.id is None:
                continue
            result.append(
                MemoryCardRead(
                    id=r.id,
                    title=r.title or "",
                    content=r.content or "",
                    image_paths=_decode_image_paths(r.image_paths_json),
                    created_at=r.created_at,
                )
            )
        return result


@app.post("/api/memory-cards", response_model=MemoryCardRead)
async def create_memory_card(payload: MemoryCardCreate):
    if not USE_SQLITE:
        now = datetime.utcnow()
        card_id = await asyncio.to_thread(allocate_memory_card_id)
        image_paths = list(payload.image_paths or [])
        await asyncio.to_thread(
            upsert_memory_card,
            card_id=int(card_id),
            title=payload.title or "",
            content=payload.content or "",
            image_paths=image_paths,
            created_at=now,
            updated_at=now,
        )
        return MemoryCardRead(
            id=int(card_id),
            title=payload.title or "",
            content=payload.content or "",
            image_paths=image_paths,
            created_at=now,
        )

    now = datetime.utcnow()
    row = MemoryCardDB(
        title=(payload.title or ""),
        content=(payload.content or ""),
        image_paths_json=_encode_image_paths(payload.image_paths),
        created_at=now,
        updated_at=now,
    )
    with get_session() as session:
        session.add(row)
        session.commit()
        session.refresh(row)
        if row.id is None:
            raise HTTPException(status_code=500, detail="Failed to create memory card.")
        # Mongo: persist memory card meta (Mongo is source for card refs).
        if row.id is not None:
            image_paths = _decode_image_paths(row.image_paths_json)
            await asyncio.to_thread(
                upsert_memory_card,
                card_id=int(row.id),
                title=row.title or "",
                content=row.content or "",
                image_paths=image_paths,
                created_at=row.created_at,
                updated_at=row.updated_at,
            )

        return MemoryCardRead(
            id=row.id,
            title=row.title or "",
            content=row.content or "",
            image_paths=_decode_image_paths(row.image_paths_json),
            created_at=row.created_at,
        )


@app.put("/api/memory-cards/{card_id}", response_model=MemoryCardRead)
async def update_memory_card(card_id: int, payload: MemoryCardUpdate):
    # Update SQLite (existing) and Mongo (source-of-truth for enhanced/refs).
    if not USE_SQLITE:
        now = datetime.utcnow()
        doc = await asyncio.to_thread(get_memory_card_from_mongo, card_id)
        if not doc:
            raise HTTPException(status_code=404, detail="Memory card not found.")

        title = payload.title if payload.title is not None else (doc.get("title") or "")
        content = payload.content if payload.content is not None else (doc.get("content") or "")

        if payload.image_paths is not None:
            image_paths = list(payload.image_paths)
        else:
            image_ids = doc.get("image_ids") or []
            image_paths = [str(x) for x in image_ids] if isinstance(image_ids, list) else []

        created_at = doc.get("created_at") or now
        await asyncio.to_thread(
            upsert_memory_card,
            card_id=int(card_id),
            title=title or "",
            content=content or "",
            image_paths=image_paths,
            created_at=created_at,
            updated_at=now,
        )

        return MemoryCardRead(
            id=int(card_id),
            title=title or "",
            content=content or "",
            image_paths=image_paths,
            created_at=created_at,
        )

    with get_session() as session:
        row = session.get(MemoryCardDB, card_id)
        if row is None:
            raise HTTPException(status_code=404, detail="Memory card not found.")

        if payload.title is not None:
            row.title = payload.title
        if payload.content is not None:
            row.content = payload.content
        if payload.image_paths is not None:
            row.image_paths_json = _encode_image_paths(payload.image_paths)
        row.updated_at = datetime.utcnow()

        session.add(row)
        session.commit()
        session.refresh(row)

        if row.id is None:
            raise HTTPException(status_code=500, detail="Failed to update memory card.")

        image_paths = _decode_image_paths(row.image_paths_json)
        if mongodb_available():
            await asyncio.to_thread(
                upsert_memory_card,
                card_id=card_id,
                title=row.title or "",
                content=row.content or "",
                image_paths=image_paths,
                created_at=row.created_at,
                updated_at=row.updated_at,
            )

        return MemoryCardRead(
            id=row.id,
            title=row.title or "",
            content=row.content or "",
            image_paths=image_paths,
            created_at=row.created_at,
        )


@app.delete("/api/memory-cards/{card_id}")
async def delete_memory_card(card_id: int, background_tasks: BackgroundTasks):
    # 1) Mongo (soft delete) - UI 列表从 Mongo 读，所以这里必须做。
    if mongodb_available():
        await asyncio.to_thread(delete_memory_card_from_mongo, card_id)
    elif not USE_SQLITE:
        raise HTTPException(status_code=503, detail="MongoDB is not available.")

    # 2) SQLite (hard delete) - 你要求 db 也删除掉。
    if USE_SQLITE:
        with get_session() as session:
            row = session.get(MemoryCardDB, card_id)
            if row is not None:
                session.delete(row)
                session.commit()

    background_tasks.add_task(_purge_unused_images_and_files_background)
    return {"status": "ok"}


@app.get("/api/story-articles", response_model=List[StoryArticleRead])
async def list_story_articles():
    # Mongo-first: story card meta should come from Mongo.
    if mongodb_available():
        docs = await asyncio.to_thread(list_story_cards_from_mongo)
        if docs:
            out: List[StoryArticleRead] = []
            for d in docs:
                try:
                    cid = int(d.get("card_id"))
                except Exception:
                    continue

                cover_raw = d.get("cover_img_id")
                cover_id: Optional[int] = None
                if cover_raw is not None:
                    try:
                        cover_id = int(cover_raw)
                    except Exception:
                        cover_id = None

                image_ids_raw = d.get("image_ids") or []
                image_photo_ids: List[int] = []
                if isinstance(image_ids_raw, list):
                    for x in image_ids_raw:
                        try:
                            ix = int(x)
                            if ix > 0:
                                image_photo_ids.append(ix)
                        except Exception:
                            continue

                out.append(
                    StoryArticleRead(
                        id=cid,
                        title=(d.get("title") or "").strip(),
                        content=(d.get("content") or "").strip(),
                        cover_photo_id=cover_id,
                        image_photo_ids=image_photo_ids,
                        reading_minutes=int(d.get("reading_minutes") or 1),
                        created_at=d.get("created_at"),
                    )
                )
            return out

        if MONGODB_ONLY_READS:
            # Mongo 可用但没有数据：强制不回退 SQLite。
            return []

    # Fallback to SQLite.
    with get_session() as session:
        rows = session.exec(select(StoryArticleDB).order_by(StoryArticleDB.id.desc())).all()
        result: List[StoryArticleRead] = []
        for r in rows:
            if r.id is None:
                continue
            image_ids: List[int]
            try:
                parsed = json.loads(r.image_photo_ids_json or "[]")
                if isinstance(parsed, list):
                    image_ids = [int(x) for x in parsed if isinstance(x, (int, float, str)) and str(x).strip()]
                else:
                    image_ids = []
            except Exception:
                image_ids = []
            result.append(
                StoryArticleRead(
                    id=r.id,
                    title=r.title or "",
                    content=r.content or "",
                    cover_photo_id=r.cover_photo_id,
                    image_photo_ids=image_ids,
                    reading_minutes=r.reading_minutes or 1,
                    created_at=r.created_at,
                )
            )
        return result


@app.delete("/api/story-articles/{card_id}")
async def delete_story_article(card_id: int, background_tasks: BackgroundTasks):
    if mongodb_available():
        await asyncio.to_thread(delete_story_card_from_mongo, card_id)
    elif not USE_SQLITE:
        raise HTTPException(status_code=503, detail="MongoDB is not available.")

    if USE_SQLITE:
        with get_session() as session:
            row = session.get(StoryArticleDB, card_id)
            if row is not None:
                session.delete(row)
                session.commit()

    background_tasks.add_task(_purge_unused_images_and_files_background)
    return {"status": "ok"}


@app.post("/api/story-articles", response_model=StoryArticleRead)
async def create_story_article(payload: StoryArticleCreate):
    if not USE_SQLITE:
        now = datetime.utcnow()
        card_id = await asyncio.to_thread(allocate_story_card_id)
        image_ids = payload.image_photo_ids or []
        safe_ids: List[int] = []
        for x in image_ids:
            try:
                v = int(x)
                if v > 0:
                    safe_ids.append(v)
            except Exception:
                continue

        await asyncio.to_thread(
            upsert_story_card,
            card_id=int(card_id),
            title=payload.title or "",
            content=payload.content or "",
            cover_photo_id=payload.cover_photo_id,
            image_photo_ids=safe_ids,
            reading_minutes=payload.reading_minutes or 1,
            created_at=now,
            updated_at=now,
        )

        return StoryArticleRead(
            id=int(card_id),
            title=payload.title or "",
            content=payload.content or "",
            cover_photo_id=payload.cover_photo_id,
            image_photo_ids=safe_ids,
            reading_minutes=payload.reading_minutes or 1,
            created_at=now,
        )

    now = datetime.utcnow()
    image_ids = payload.image_photo_ids or []
    safe_ids: List[int] = []
    for x in image_ids:
        try:
            v = int(x)
            if v > 0:
                safe_ids.append(v)
        except Exception:
            continue

    row = StoryArticleDB(
        title=(payload.title or ""),
        content=(payload.content or ""),
        cover_photo_id=payload.cover_photo_id,
        image_photo_ids_json=json.dumps(safe_ids, ensure_ascii=False),
        reading_minutes=payload.reading_minutes or 1,
        created_at=now,
        updated_at=now,
    )

    with get_session() as session:
        session.add(row)
        session.commit()
        session.refresh(row)
        if row.id is None:
            raise HTTPException(status_code=500, detail="Failed to create story article.")

        # Mongo: persist story card meta
        if row.id is not None:
            await asyncio.to_thread(
                upsert_story_card,
                card_id=int(row.id),
                title=row.title or "",
                content=row.content or "",
                cover_photo_id=row.cover_photo_id,
                image_photo_ids=image_ids,
                reading_minutes=row.reading_minutes or 1,
                created_at=row.created_at,
                updated_at=row.updated_at,
            )

        return StoryArticleRead(
            id=row.id,
            title=row.title or "",
            content=row.content or "",
            cover_photo_id=row.cover_photo_id,
            image_photo_ids=safe_ids,
            reading_minutes=row.reading_minutes or 1,
            created_at=row.created_at,
        )


@app.post("/api/trips", response_model=TripRead)
async def create_trip(trip: TripCreate):
    title = (trip.title or "").strip()
    if not title:
        raise HTTPException(status_code=400, detail="Trip title is required.")
    if not trip.points:
        raise HTTPException(status_code=400, detail="At least one check-in point is required.")

    if not USE_SQLITE:
        now = datetime.utcnow()
        trip_id = await asyncio.to_thread(allocate_trip_id)

        loc_points: List[Dict[str, Any]] = []
        points_read: List[CheckInPointRead] = []

        for idx, p in enumerate(trip.points):
            photo_ids = _merge_checkin_photo_ids(p)

            if photo_ids:
                await asyncio.to_thread(
                    set_default_location_time_if_missing,
                    photo_ids=photo_ids,
                    default_location_name=(p.location_name or "").strip(),
                    default_taken_at=p.time,
                )

            point_id = f"pt_{len(loc_points)}"
            loc_points.append(
                {
                    "point_id": point_id,
                    "location_name": (p.location_name or "").strip(),
                    "latitude": float(p.latitude),
                    "longitude": float(p.longitude),
                    "coordinate_system": (p.coordinate_system or "GCJ-02").strip()
                    if p.coordinate_system is not None
                    else "GCJ-02",
                    "time": p.time,
                    "note": (p.note or "").strip(),
                    "image_ids": [str(x) for x in photo_ids if x is not None],
                }
            )
            points_read.append(
                CheckInPointRead(
                    id=idx,
                    location_name=(p.location_name or "").strip(),
                    latitude=float(p.latitude),
                    longitude=float(p.longitude),
                    coordinate_system=(p.coordinate_system or "GCJ-02").strip()
                    if p.coordinate_system is not None
                    else "GCJ-02",
                    note=(p.note or "").strip(),
                    photo_ids=photo_ids,
                    time=p.time,
                )
            )

        cover_img_id: Optional[int] = None
        if loc_points:
            img_ids = loc_points[0].get("image_ids") or []
            if isinstance(img_ids, list) and img_ids:
                first = img_ids[0]
                cover_img_id = int(first) if str(first).isdigit() else None

        await asyncio.to_thread(
            upsert_location_card,
            card_id=int(trip_id),
            title=title or "",
            points=loc_points,
            cover_img_id=cover_img_id,
            created_at=now,
            updated_at=now,
        )

        return TripRead(
            id=int(trip_id),
            title=title or "",
            points=points_read,
            created_at=now,
        )

    try:
        with get_session() as session:
            trip_row = TripDB(title=title, created_at=datetime.utcnow())
            session.add(trip_row)
            session.flush()
            if trip_row.id is None:
                session.rollback()
                raise HTTPException(status_code=500, detail="Failed to create trip record.")

            loc_points: List[Dict[str, Any]] = []
            for p in trip.points:
                photo_ids = _merge_checkin_photo_ids(p)
                point_id = f"pt_{len(loc_points)}"
                pt = CheckInPointDB(
                    trip_id=trip_row.id,
                    location_name=(p.location_name or "").strip(),
                    latitude=float(p.latitude),
                    longitude=float(p.longitude),
                    coordinate_system=(p.coordinate_system or "GCJ-02").strip() or "GCJ-02",
                    note=(p.note or "").strip(),
                    photo_ids_json=_encode_photo_ids(photo_ids),
                    time=p.time,
                )
                session.add(pt)

                # Keep Mongo enhanced metadata in sync for photos
                if photo_ids:
                    set_default_location_time_if_missing(
                        photo_ids=photo_ids,
                        default_location_name=(p.location_name or "").strip(),
                        default_taken_at=p.time,
                    )

                loc_points.append(
                    {
                        "point_id": point_id,
                        "location_name": (p.location_name or "").strip(),
                        "latitude": float(p.latitude),
                        "longitude": float(p.longitude),
                        "coordinate_system": (p.coordinate_system or "GCJ-02").strip()
                        if p.coordinate_system is not None
                        else "GCJ-02",
                        "time": p.time,
                        "note": (p.note or "").strip(),
                        "image_ids": [str(x) for x in photo_ids if x is not None],
                    }
                )

            session.commit()
            session.refresh(trip_row)
            # Mongo: persist location card meta
            if trip_row.id is not None:
                cover_img_id = None
                if loc_points:
                    final_first = loc_points[0]
                    img_ids = final_first.get("image_ids") or []
                    if isinstance(img_ids, list) and img_ids:
                        # img_ids are strings in our mongo schema
                        first = img_ids[0]
                        cover_img_id = int(first) if str(first).isdigit() else None

                await asyncio.to_thread(
                    upsert_location_card,
                    card_id=int(trip_row.id),
                    title=trip_row.title or "",
                    points=loc_points,
                    cover_img_id=cover_img_id,
                    created_at=trip_row.created_at,
                    updated_at=trip_row.created_at,
                )

            return _trip_to_read(session, trip_row)
    except HTTPException:
        raise
    except Exception as e:
        logger.exception("create_trip failed: %s", e)
        raise HTTPException(status_code=500, detail="Failed to create trip.") from e


@app.get("/api/trips", response_model=List[TripRead])
async def list_trips():
    """获取所有行程列表：Mongo-first（location_cards），回退 SQLite。"""
    if mongodb_available():
        docs = await asyncio.to_thread(list_location_cards_from_mongo)
        if docs:
            out: List[TripRead] = []
            for d in docs:
                try:
                    tid = int(d.get("card_id"))
                except Exception:
                    continue

                points_raw = d.get("points") or []
                points: List[CheckInPointRead] = []
                if isinstance(points_raw, list):
                    for i, p in enumerate(points_raw):
                        if not isinstance(p, dict):
                            continue
                        try:
                            pid = int(p.get("point_id")) if str(p.get("point_id", "")).isdigit() else i
                        except Exception:
                            pid = i

                        photo_ids: List[int] = []
                        ids_raw = p.get("image_ids") or []
                        if isinstance(ids_raw, list):
                            for x in ids_raw:
                                try:
                                    v = int(x)
                                    if v > 0:
                                        photo_ids.append(v)
                                except Exception:
                                    continue

                        points.append(
                            CheckInPointRead(
                                id=int(pid),
                                location_name=str(p.get("location_name") or ""),
                                latitude=float(p.get("latitude") or 0.0),
                                longitude=float(p.get("longitude") or 0.0),
                                coordinate_system=str(p.get("coordinate_system") or "GCJ-02"),
                                note=str(p.get("note") or ""),
                                photo_ids=photo_ids,
                                time=p.get("time"),
                            )
                        )

                out.append(
                    TripRead(
                        id=tid,
                        title=str(d.get("title") or ""),
                        points=points,
                        created_at=d.get("created_at"),
                    )
                )

            return out

        if MONGODB_ONLY_READS:
            # Mongo 可用但没有数据：强制不回退 SQLite。
            return []

    # Fallback SQLite
    with get_session() as session:
        rows = session.exec(select(TripDB).order_by(TripDB.id.desc())).all()
        return [_trip_to_read(session, row) for row in rows]


@app.get("/api/trips/{trip_id}", response_model=TripRead)
async def get_trip(trip_id: int):
    # Mongo-first
    if mongodb_available():
        doc = await asyncio.to_thread(get_location_card_from_mongo, trip_id)
        if doc:
            points_raw = doc.get("points") or []
            points: List[CheckInPointRead] = []
            if isinstance(points_raw, list):
                for i, p in enumerate(points_raw):
                    if not isinstance(p, dict):
                        continue
                    photo_ids: List[int] = []
                    ids_raw = p.get("image_ids") or []
                    if isinstance(ids_raw, list):
                        for x in ids_raw:
                            try:
                                v = int(x)
                                if v > 0:
                                    photo_ids.append(v)
                            except Exception:
                                continue

                    points.append(
                        CheckInPointRead(
                            id=i,
                            location_name=str(p.get("location_name") or ""),
                            latitude=float(p.get("latitude") or 0.0),
                            longitude=float(p.get("longitude") or 0.0),
                            coordinate_system=str(p.get("coordinate_system") or "GCJ-02"),
                            note=str(p.get("note") or ""),
                            photo_ids=photo_ids,
                            time=p.get("time"),
                        )
                    )

            return TripRead(
                id=int(doc.get("card_id")),
                title=str(doc.get("title") or ""),
                points=points,
                created_at=doc.get("created_at"),
            )

        if MONGODB_ONLY_READS:
            raise HTTPException(
                status_code=404,
                detail="Trip not found in MongoDB (MONGODB_ONLY_READS is enabled).",
            )

    # Fallback SQLite
    try:
        with get_session() as session:
            row = session.get(TripDB, trip_id)
            if row is None:
                raise HTTPException(status_code=404, detail="Trip not found.")
            return _trip_to_read(session, row)
    except HTTPException:
        raise
    except Exception as e:
        logger.exception("get_trip failed: %s", e)
        raise HTTPException(status_code=500, detail="Failed to load trip.") from e


@app.delete("/api/trips/{trip_id}")
async def delete_trip(trip_id: int, background_tasks: BackgroundTasks):
    if mongodb_available():
        await asyncio.to_thread(delete_location_card_from_mongo, trip_id)
    elif not USE_SQLITE:
        raise HTTPException(status_code=503, detail="MongoDB is not available.")

    if USE_SQLITE:
        # Explicitly delete child points first to avoid FK/cascade issues.
        with get_session() as session:
            session.exec(
                select(CheckInPointDB).where(CheckInPointDB.trip_id == trip_id)
            )  # keep session aware; selection not strictly needed
            pts = session.exec(
                select(CheckInPointDB).where(CheckInPointDB.trip_id == trip_id)
            ).all()
            for p in pts:
                session.delete(p)

            trip_row = session.get(TripDB, trip_id)
            if trip_row is not None:
                session.delete(trip_row)
            session.commit()

    background_tasks.add_task(_purge_unused_images_and_files_background)
    return {"status": "ok"}


async def enhance_cover_image(photo_id: int) -> None:
    """
    Placeholder: AI enhancement for a cover image.

    Must be non-blocking and safe to run multiple times. It writes a sidecar JSON
    next to the image, using atomic replace to avoid race conditions.
    """
    try:
        pid = int(photo_id)
    except Exception:
        return
    if pid <= 0:
        return

    try:
        with get_session() as session:
            photo: Optional[Photo] = session.get(Photo, pid)  # type: ignore[arg-type]
    except Exception as e:
        logger.error(f"Cover enhance failed: DB error: {e}", exc_info=True)
        return
    if not photo:
        return

    try:
        abs_path = _build_photo_path(photo.relative_path)
        if not abs_path.exists() or not abs_path.is_file():
            return

        sidecar_path = abs_path.with_suffix(".cover.json")
        if sidecar_path.exists():
            try:
                cached = json.loads(sidecar_path.read_text(encoding="utf-8"))
                done = bool(cached.get("enhanced"))
                if done:
                    return
            except Exception:
                pass

        payload = {
            "photo_id": photo.id,
            "filename": photo.filename,
            "relative_path": photo.relative_path,
            "url": f"/api/photos/{photo.id}/file",
            "enhanced": False,
            "message": "placeholder - enhancement not implemented yet",
            "generated_at": datetime.utcnow().isoformat(),
        }
        tmp_path = sidecar_path.with_suffix(".cover.json.tmp")
        tmp_path.write_text(json.dumps(payload, ensure_ascii=False, indent=2), encoding="utf-8")
        os.replace(tmp_path, sidecar_path)
    except Exception as e:
        logger.error(f"Cover enhance failed for photo_id={pid}: {e}", exc_info=True)

async def pre_process_vision_descriptions(photo_ids: List[int]) -> None:
    """
    After upload, generate AI vision descriptions for photos and write sidecar JSON files.
    Sidecar path: <photo_file>.json (same directory, same basename).
    """
    try:
        ids = [int(x) for x in photo_ids if isinstance(x, int) or (isinstance(x, str) and str(x).isdigit())]
    except Exception:
        ids = []
    ids = [x for x in ids if x > 0]
    if not ids:
        return

    api_key = os.environ.get("DEEPSEEK_API_KEY", "").strip()
    if not api_key:
        logger.info("Vision pre-process skipped: DEEPSEEK_API_KEY is not set.")
        return

    try:
        if USE_SQLITE:
            with get_session() as session:
                photos: List[Photo] = session.exec(
                    select(Photo).where(Photo.id.in_(ids))
                ).all()  # type: ignore[arg-type]
        else:
            from types import SimpleNamespace

            mongo_docs: Dict[str, Dict[str, Any]] = await asyncio.to_thread(
                get_enhanced_docs, ids
            )
            photos = []
            for pid_str, d in (mongo_docs or {}).items():
                try:
                    pid = int(pid_str)
                except Exception:
                    continue
                photos.append(
                    SimpleNamespace(
                        id=pid,
                        filename=d.get("filename") or "",
                        relative_path=d.get("relative_path") or "",
                        mime_type=d.get("mime_type") or "image/jpeg",
                        filesize=d.get("filesize") or 0,
                        created_at=d.get("created_at") or datetime.utcnow(),
                        updated_at=d.get("updated_at") or datetime.utcnow(),
                        description=merge_description(None, d),
                    )
                )
    except Exception as e:
        logger.error(f"Vision pre-process failed: DB query error: {e}", exc_info=True)
        return

    for photo in photos:
        try:
            abs_path = _build_photo_path(photo.relative_path)
            if not abs_path.exists() or not abs_path.is_file():
                logger.error(f"Vision pre-process skipped: file not found for photo_id={photo.id}: {abs_path}")
                continue

            sidecar_path = abs_path.with_suffix(".json")
            # 幂等性：如果 sidecar 已存在且包含 description，则跳过预处理，避免重复看图与竞态覆盖
            if sidecar_path.exists():
                try:
                    cached = json.loads(sidecar_path.read_text(encoding="utf-8"))
                    cached_desc = (cached.get("description") or "").strip()
                    if cached_desc:
                        # Sidecar 已有描述：Mongo 可能尚未写入（Mongo 启用较晚时常见）。
                        if mongodb_available() and photo.id is not None:
                            await asyncio.to_thread(
                                patch_enhanced,
                                img_id=int(photo.id),
                                base_photo={
                                    "filename": photo.filename,
                                    "relative_path": photo.relative_path,
                                    "mime_type": photo.mime_type,
                                    "filesize": photo.filesize,
                                    "created_at": photo.created_at,
                                    "updated_at": photo.updated_at,
                                    "description": photo.description,
                                },
                                patch={"description": cached_desc},
                            )
                        logger.info(
                            f"Skip vision pre-process: cache already exists for photo_id={photo.id}, json={sidecar_path}"
                        )
                        continue
                except Exception as e:
                    logger.info(
                        f"Vision pre-process: cache exists but invalid; will regenerate. photo_id={photo.id}, json={sidecar_path}, err={e}"
                    )

            content = abs_path.read_bytes()
            b64 = base64.b64encode(content).decode("utf-8")
            mime = (photo.mime_type or "image/jpeg").strip()
            image_data_url = f"data:{mime};base64,{b64}"

            # _call_deepseek_vision is blocking (urllib); run in a thread.
            desc = await asyncio.to_thread(_call_deepseek_vision, image_data_url, api_key)

            payload = {
                "photo_id": photo.id,
                "filename": photo.filename,
                "relative_path": photo.relative_path,
                "url": f"/api/photos/{photo.id}/file",
                "description": desc,
                "generated_at": datetime.utcnow().isoformat(),
                "provider": "deepseek",
                "model": DEEPSEEK_VISION_MODEL,
            }
            # 原子写入：先写入临时文件，再 replace 为正式 sidecar，避免读到半截 JSON
            tmp_path = sidecar_path.with_suffix(".json.tmp")
            tmp_path.write_text(json.dumps(payload, ensure_ascii=False, indent=2), encoding="utf-8")
            os.replace(tmp_path, sidecar_path)

            # 同步写入 Mongo：让 Mongo 成为增强信息源（描述用于弹窗/排序等）。
            if mongodb_available() and photo.id is not None:
                await asyncio.to_thread(
                    patch_enhanced,
                    img_id=int(photo.id),
                    base_photo={
                        "filename": photo.filename,
                        "relative_path": photo.relative_path,
                        "mime_type": photo.mime_type,
                        "filesize": photo.filesize,
                        "created_at": photo.created_at,
                        "updated_at": photo.updated_at,
                        "description": photo.description,
                    },
                    patch={"description": desc},
                )
            logger.info(f"Vision pre-process success: photo_id={photo.id}, json={sidecar_path}")
        except Exception as e:
            logger.error(f"Vision pre-process failed for photo_id={getattr(photo, 'id', '?')}: {e}", exc_info=True)


async def pre_process_face_people(
    photo_ids: List[int],
    *,
    mode: str = "balanced",
    force: bool = False,
) -> None:
    """
    After upload, run face recognition and write people tags into Mongo (`img_people`).

    - Uses `ENCODINGS_FILE` as the source of enrolled identities.
    - Writes only when Mongo is available.
    - By default, does NOT overwrite existing non-empty `img_people` unless force=True.
    """
    if not mongodb_available():
        return

    # Fast exit when face_recognition isn't installed or no encodings exist.
    if getattr(organizer_logic, "face_recognition", None) is None:
        logger.info("Face pre-process skipped: face_recognition is not installed.")
        return

    try:
        enc_path = str(ENCODINGS_FILE)
        if not os.path.exists(enc_path) or os.path.getsize(enc_path) <= 0:
            logger.info("Face pre-process skipped: encodings file missing/empty.")
            return
    except Exception:
        return

    try:
        ids = [
            int(x)
            for x in photo_ids
            if isinstance(x, int) or (isinstance(x, str) and str(x).isdigit())
        ]
    except Exception:
        ids = []
    ids = [x for x in ids if x > 0]
    if not ids:
        return

    try:
        known_encodings, known_names = load_face_encodings(str(ENCODINGS_FILE))
    except Exception as e:
        logger.info(f"Face pre-process skipped: failed to load encodings: {e}")
        return

    if not known_encodings or not known_names:
        return

    mongo_docs: Dict[str, Dict[str, Any]] = await asyncio.to_thread(get_enhanced_docs, ids)

    for pid in ids:
        try:
            d = mongo_docs.get(str(pid)) or {}
            existing_people = extract_people(d) or []
            if (not force) and existing_people:
                continue

            rel = str(d.get("relative_path") or "")
            if not rel:
                base = await asyncio.to_thread(get_image_from_mongo, pid)
                rel = str((base or {}).get("relative_path") or "")
                if not rel:
                    continue

            abs_path = _build_photo_path(rel)
            if not abs_path.exists() or not abs_path.is_file():
                continue

            names = await asyncio.to_thread(
                recognize_faces, str(abs_path), known_encodings, known_names, mode
            )
            if not names:
                names = []
            # Normalize + drop unknown + unique
            final_names: List[str] = []
            seen: set[str] = set()
            for n in names:
                s = str(n).strip()
                if not s or s.lower() == "unknown":
                    continue
                if s not in seen:
                    seen.add(s)
                    final_names.append(s)

            base_photo = {
                "filename": str(d.get("filename") or ""),
                "relative_path": rel,
                "mime_type": d.get("mime_type", None),
                "filesize": d.get("filesize", None),
                "created_at": d.get("created_at") or datetime.utcnow(),
                "updated_at": d.get("updated_at") or datetime.utcnow(),
                "description": d.get("img_description", None),
            }
            await asyncio.to_thread(
                patch_enhanced,
                img_id=int(pid),
                base_photo=base_photo,
                patch={"person_names": final_names},
            )
        except Exception as e:
            logger.warning(f"Face pre-process failed for photo_id={pid}: {e}")


@app.get("/api/photos", response_model=List[PhotoRead])
async def list_photos(offset: int = 0, limit: int = 50):
    """List photos with basic pagination."""
    # Mongo-first
    if mongodb_available():
        docs = await asyncio.to_thread(list_images_from_mongo, offset, limit)
        if docs:
            out: List[PhotoRead] = []
            for d in docs:
                try:
                    pid = int(d.get("img_id"))
                except Exception:
                    continue
                out.append(
                    PhotoRead(
                        id=pid,
                        filename=str(d.get("filename") or ""),
                        description=merge_description(
                            None, d
                        ),
                        url=f"/api/photos/{pid}/file",
                        created_at=d.get("created_at"),
                        updated_at=d.get("updated_at"),
                    )
                )
            return out

        if MONGODB_ONLY_READS:
            # Mongo 可用但没有数据：强制不回退 SQLite。
            return []

    # Fallback to SQLite
    with get_session() as session:
        statement = (
            select(Photo)
            .order_by(Photo.created_at.desc())
            .offset(max(offset, 0))
            .limit(max(min(limit, 200), 1))
        )
        photos = session.exec(statement).all()

    return [
        PhotoRead(
            id=p.id,  # type: ignore[arg-type]
            filename=p.filename,
            description=p.description,
            url=f"/api/photos/{p.id}/file",  # type: ignore[union-attr]
            created_at=p.created_at,
            updated_at=p.updated_at,
        )
        for p in photos
    ]


@app.get("/api/photos-advanced", response_model=List[PhotoAdvancedRead])
async def list_photos_advanced(
    sort: str = "time",  # 'people' | 'location' | 'time'
    person: Optional[str] = None,
    offset: int = 0,
    limit: int = 200,
):
    """
    Returns photos enriched with people, location and taken_at metadata,
    supporting basic sorting and optional person filtering for the mobile gallery.
    """
    sort = (sort or "time").lower().strip()
    if sort not in {"people", "location", "time"}:
        sort = "time"

    target_person = (person or "").strip().lower()

    # Mongo-first: use Mongo docs for base + enhanced fields, no SQLite/EXIF/face fallback.
    if mongodb_available():
        docs = await asyncio.to_thread(list_images_from_mongo, offset, limit)
        enriched: List[PhotoAdvancedRead] = []

        for d in docs:
            try:
                pid = int(d.get("img_id"))
            except Exception:
                continue

            # Map Mongo document shape to API shape:
            # img_id, img_people, img_location.name, img_time.taken_at, created_at
            taken_at = extract_taken_at(d)
            created_at = d.get("created_at")
            if not isinstance(created_at, datetime):
                created_at = None
            taken_at_final = taken_at or created_at or datetime.fromtimestamp(0)

            location_raw = extract_location_name(d)
            location = (location_raw or "").strip() or None
            lat, lng = extract_location_geo(d)
            if (lat is None or lng is None or not location):
                geo_entry = _get_photo_geo_entry(pid)
                if geo_entry:
                    if not location and geo_entry.get("location"):
                        location = str(geo_entry["location"]).strip() or None
                    if lat is None or lng is None:
                        lat = geo_entry.get("latitude")
                        lng = geo_entry.get("longitude")

            raw_people = extract_people(d) or []
            person_names: List[str] = []
            seen_people: set[str] = set()
            for p in raw_people:
                name = str(p).strip()
                if not name:
                    continue
                # Keep original display casing while deduping by lowercase.
                k = name.lower()
                if k in seen_people:
                    continue
                seen_people.add(k)
                person_names.append(name)

            if target_person:
                if not any(p.lower() == target_person for p in person_names):
                    continue
            elif sort == "people" and not person_names:
                continue

            enriched.append(
                PhotoAdvancedRead(
                    id=pid,
                    url=f"/api/photos/{pid}/file",
                    person_names=person_names,
                    location=location,
                    latitude=lat,
                    longitude=lng,
                    taken_at=taken_at_final,
                )
            )

        if sort == "location":
            enriched.sort(key=lambda p: (p.location or "").lower(), reverse=True)
        elif sort == "people":
            def _people_key(p: PhotoAdvancedRead):
                first = p.person_names[0].lower() if p.person_names else ""
                ts = p.taken_at.timestamp() if p.taken_at else 0.0
                return (first, -ts)

            enriched.sort(key=_people_key)
        else:  # time
            enriched.sort(key=lambda p: p.taken_at or datetime.fromtimestamp(0), reverse=True)

        return enriched

    # Fallback SQLite (only when Mongo is unavailable).
    if MONGODB_ONLY_READS:
        raise HTTPException(
            status_code=503,
            detail="MongoDB is required (MONGODB_ONLY_READS is enabled).",
        )
    if sort == "people" or target_person:
        return []
    with get_session() as session:
        statement = (
            select(Photo)
            .order_by(Photo.created_at.desc())
            .offset(max(offset, 0))
            .limit(max(min(limit, 500), 1))
        )
        photo_rows: List[Photo] = session.exec(statement).all()

    enriched: List[PhotoAdvancedRead] = []
    geo_map = _read_photo_geo_map()
    for row in photo_rows:
        if row.id is None:
            continue
        geo_entry = geo_map.get(str(row.id), {})
        enriched.append(
            PhotoAdvancedRead(
                id=row.id,
                url=f"/api/photos/{row.id}/file",
                person_names=[],
                location=(str(geo_entry.get("location") or "").strip() or None),
                latitude=geo_entry.get("latitude"),
                longitude=geo_entry.get("longitude"),
                taken_at=row.created_at,
            )
        )
    return enriched


@app.get("/api/photos/{photo_id}", response_model=PhotoRead)
async def get_photo(photo_id: int):
    """Return metadata for a single photo."""
    # Mongo-first
    if mongodb_available():
        doc = await asyncio.to_thread(get_image_from_mongo, photo_id)
        if doc:
            return PhotoRead(
                id=photo_id,
                filename=str(doc.get("filename") or ""),
                description=merge_description(None, doc),
                url=f"/api/photos/{photo_id}/file",
                created_at=doc.get("created_at"),
                updated_at=doc.get("updated_at"),
            )

    # Fallback SQLite
    if MONGODB_ONLY_READS:
        raise HTTPException(
            status_code=503,
            detail="MongoDB is required (MONGODB_ONLY_READS is enabled).",
        )
    with get_session() as session:
        photo = session.get(Photo, photo_id)
        if not photo:
            raise HTTPException(status_code=404, detail="Photo not found.")

        mongo_docs: Dict[str, Dict[str, Any]] = {}
        if photo.id is not None:
            mongo_docs = await asyncio.to_thread(get_enhanced_docs, [photo.id])

        return PhotoRead(
            id=photo.id,  # type: ignore[arg-type]
            filename=photo.filename,
            description=merge_description(
                photo.description,
                mongo_docs.get(str(photo.id)) if photo.id is not None else None,
            ),
            url=f"/api/photos/{photo.id}/file",  # type: ignore[union-attr]
            created_at=photo.created_at,
            updated_at=photo.updated_at,
        )


@app.get("/api/photos/{photo_id}/file")
async def get_photo_file(photo_id: int):
    """Return the binary image data for a photo."""
    # Mongo-first
    if mongodb_available():
        doc = await asyncio.to_thread(get_image_from_mongo, photo_id)
        if doc and doc.get("relative_path"):
            relative_path = str(doc.get("relative_path"))
            absolute_path = _build_photo_path(relative_path)
            exists = absolute_path.exists() and absolute_path.is_file()

            _debug_log(
                "main.py:get_photo_file",
                "serving photo file (mongo)",
                {
                    "photo_id": photo_id,
                    "relative_path": relative_path,
                    "absolute_path": str(absolute_path),
                    "exists": exists,
                },
                hypothesis_id="H_image_request_path",
                run_id="pre-fix",
            )

            if not exists:
                raise HTTPException(
                    status_code=404, detail="Photo file not found on disk."
                )

            return FileResponse(
                absolute_path,
                media_type=str(doc.get("mime_type") or "image/jpeg"),
                filename=str(doc.get("filename") or "upload"),
            )

    # Fallback SQLite
    if MONGODB_ONLY_READS:
        raise HTTPException(
            status_code=503,
            detail="MongoDB is required (MONGODB_ONLY_READS is enabled).",
        )
    with get_session() as session:
        photo = session.get(Photo, photo_id)
        if not photo:
            # #region agent log
            _debug_log(
                "main.py:get_photo_file",
                "photo id not found in DB",
                {"photo_id": photo_id},
                hypothesis_id="H_missing_photo",
                run_id="pre-fix",
            )
            # #endregion
            raise HTTPException(status_code=404, detail="Photo not found.")

        absolute_path = _build_photo_path(photo.relative_path)
        exists = absolute_path.exists() and absolute_path.is_file()

        _debug_log(
            "main.py:get_photo_file",
            "serving photo file (sqlite)",
            {
                "photo_id": photo_id,
                "relative_path": photo.relative_path,
                "absolute_path": str(absolute_path),
                "exists": exists,
            },
            hypothesis_id="H_image_request_path",
            run_id="pre-fix",
        )

        if not exists:
            raise HTTPException(status_code=404, detail="Photo file not found on disk.")

        return FileResponse(
            absolute_path,
            media_type=photo.mime_type,
            filename=photo.filename,
        )


@app.patch("/api/photos/{photo_id}", response_model=PhotoRead)
async def update_photo(photo_id: int, payload: PhotoUpdate):
    """Update photo metadata such as description."""
    # Mongo-first (optional hard-mode via MONGODB_ONLY_READS).
    if mongodb_available():
        mongo_base = await asyncio.to_thread(get_image_from_mongo, photo_id)
        if mongo_base:
            description = payload.description
            if description is not None:
                created_at = mongo_base.get("created_at") or datetime.utcnow()
                updated_at = mongo_base.get("updated_at") or datetime.utcnow()
                await asyncio.to_thread(
                    patch_enhanced,
                    img_id=int(photo_id),
                    base_photo={
                        "filename": str(mongo_base.get("filename") or ""),
                        "relative_path": str(mongo_base.get("relative_path") or ""),
                        "mime_type": mongo_base.get("mime_type", None),
                        "filesize": mongo_base.get("filesize", None),
                        "created_at": created_at,
                        "updated_at": updated_at,
                        "description": mongo_base.get("img_description", None),
                    },
                    patch={"description": description},
                )

            mongo_docs = await asyncio.to_thread(get_enhanced_docs, [photo_id])
            mongo_doc = mongo_docs.get(str(photo_id))

            created_at = mongo_doc.get("created_at") if mongo_doc else mongo_base.get("created_at")
            updated_at = mongo_doc.get("updated_at") if mongo_doc else mongo_base.get("updated_at")

            # `PhotoRead` requires created_at/updated_at not-null.
            if created_at is None:
                created_at = datetime.utcnow()
            if updated_at is None:
                updated_at = datetime.utcnow()

            return PhotoRead(
                id=photo_id,
                filename=str(mongo_base.get("filename") or ""),
                description=merge_description(None, mongo_doc),
                url=f"/api/photos/{photo_id}/file",
                created_at=created_at,
                updated_at=updated_at,
            )

        if MONGODB_ONLY_READS:
            raise HTTPException(
                status_code=404,
                detail="Photo not found in MongoDB (MONGODB_ONLY_READS is enabled).",
            )

    # Fallback SQLite (only when Mongo exists but photo base doesn't, or read-only mode is disabled).
    with get_session() as session:
        photo = session.get(Photo, photo_id)
        if not photo:
            raise HTTPException(status_code=404, detail="Photo not found.")

        updated = False
        if payload.description is not None:
            photo.description = payload.description
            updated = True

        if updated:
            photo.updated_at = datetime.utcnow()
            session.add(photo)
            session.commit()
            session.refresh(photo)

    # Keep Mongo enhanced description in sync (Mongo is source of truth for enhanced photo fields).
    if payload.description is not None and photo.id is not None:
        await asyncio.to_thread(
            patch_enhanced,
            img_id=int(photo.id),
            base_photo={
                "filename": photo.filename,
                "relative_path": photo.relative_path,
                "mime_type": photo.mime_type,
                "filesize": photo.filesize,
                "created_at": photo.created_at,
                "updated_at": photo.updated_at,
            },
            patch={"description": payload.description},
        )

    mongo_docs: Dict[str, Dict[str, Any]] = {}
    if photo.id is not None:
        mongo_docs = await asyncio.to_thread(get_enhanced_docs, [photo.id])

    return PhotoRead(
        id=photo.id,  # type: ignore[arg-type]
        filename=photo.filename,
        description=merge_description(
            photo.description,
            mongo_docs.get(str(photo.id)) if photo.id is not None else None,
        ),
        url=f"/api/photos/{photo.id}/file",  # type: ignore[union-attr]
        created_at=photo.created_at,
        updated_at=photo.updated_at,
    )


def _photo_geo_file() -> Path:
    return APP_DATA_DIR / "photo_geo.json"


def _read_photo_geo_map() -> Dict[str, Dict[str, Any]]:
    try:
        data = json.loads(_photo_geo_file().read_text(encoding="utf-8"))
        if isinstance(data, dict):
            return {str(k): dict(v) for k, v in data.items() if isinstance(v, dict)}
    except (OSError, ValueError):
        pass
    return {}


def _get_photo_geo_entry(photo_id: int) -> Optional[Dict[str, Any]]:
    return _read_photo_geo_map().get(str(int(photo_id)))


def _write_photo_geo_entry(
    photo_id: int,
    location: Optional[str],
    latitude: Optional[float],
    longitude: Optional[float],
) -> None:
    data = _read_photo_geo_map()
    key = str(int(photo_id))
    prev = data.get(key, {})
    entry: Dict[str, Any] = {
        "location": location if location is not None else prev.get("location"),
        "latitude": latitude if latitude is not None else prev.get("latitude"),
        "longitude": longitude if longitude is not None else prev.get("longitude"),
    }
    data[key] = entry
    tmp = _photo_geo_file().with_suffix(".json.tmp")
    tmp.write_text(json.dumps(data, ensure_ascii=False), encoding="utf-8")
    tmp.replace(_photo_geo_file())


async def _resolve_coords_from_amap(location_name: str) -> tuple[Optional[float], Optional[float]]:
    if not location_name.strip():
        return (None, None)
    try:
        pois = await _search_places(location_name.strip(), limit=1)
        if pois and isinstance(pois[0], dict):
            loc_str = str(pois[0].get("location") or "")
            parts = loc_str.split(",")
            if len(parts) == 2:
                lng = float(parts[0])
                lat = float(parts[1])
                return (lat, lng)
    except Exception:
        pass
    return (None, None)


class PhotoEnhancedRead(BaseModel):
    person_names: List[str] = []
    location: Optional[str] = None
    latitude: Optional[float] = None
    longitude: Optional[float] = None
    taken_at: Optional[datetime] = None
    description: Optional[str] = None


class PhotoEnhancedUpdate(BaseModel):
    person_names: Optional[List[str]] = None
    taken_at: Optional[datetime] = None
    location: Optional[str] = None
    latitude: Optional[float] = None
    longitude: Optional[float] = None
    description: Optional[str] = None


class BatchPhotoLocationRequest(BaseModel):
    photo_ids: List[int]
    location: str = ""
    latitude: Optional[float] = None
    longitude: Optional[float] = None


@app.get("/api/photos/{photo_id}/enhanced", response_model=PhotoEnhancedRead)
async def get_photo_enhanced(photo_id: int):
    geo_entry = _get_photo_geo_entry(photo_id) or {}
    if mongodb_available():
        mongo_docs = await asyncio.to_thread(get_enhanced_docs, [photo_id])
        mongo_doc = mongo_docs.get(str(photo_id))
        if mongo_doc:
            lat, lng = extract_location_geo(mongo_doc)
            loc_name = extract_location_name(mongo_doc) or geo_entry.get("location")
            if lat is None or lng is None:
                lat = geo_entry.get("latitude")
                lng = geo_entry.get("longitude")
            return PhotoEnhancedRead(
                person_names=extract_people(mongo_doc) or [],
                location=loc_name,
                latitude=lat,
                longitude=lng,
                taken_at=extract_taken_at(mongo_doc),
                description=_clean_ai_plain_text(merge_description(None, mongo_doc) or "") or None,
            )

        if MONGODB_ONLY_READS:
            raise HTTPException(
                status_code=404,
                detail="Photo not found in MongoDB (MONGODB_ONLY_READS is enabled).",
            )

    # Fallback SQLite for legacy mode.
    with get_session() as session:
        photo = session.get(Photo, photo_id)
        if not photo:
            raise HTTPException(status_code=404, detail="Photo not found.")

    mongo_docs: Dict[str, Dict[str, Any]] = {}
    if photo.id is not None:
        mongo_docs = await asyncio.to_thread(get_enhanced_docs, [photo.id])

    mongo_doc = mongo_docs.get(str(photo.id)) if photo.id is not None else None
    lat, lng = extract_location_geo(mongo_doc)
    if lat is None or lng is None:
        lat = geo_entry.get("latitude")
        lng = geo_entry.get("longitude")

    return PhotoEnhancedRead(
        person_names=extract_people(mongo_doc) or [],
        location=extract_location_name(mongo_doc) or geo_entry.get("location"),
        latitude=lat,
        longitude=lng,
        taken_at=extract_taken_at(mongo_doc) or photo.created_at,
        description=_clean_ai_plain_text(merge_description(photo.description, mongo_doc) or "") or None,
    )


@app.patch("/api/photos/{photo_id}/enhanced", response_model=PhotoEnhancedRead)
async def patch_photo_enhanced(photo_id: int, payload: PhotoEnhancedUpdate):
    payload_map: Dict[str, Any]
    if hasattr(payload, "model_dump"):
        payload_map = payload.model_dump(exclude_unset=True)  # type: ignore[attr-defined]
    else:
        payload_map = payload.dict(exclude_unset=True)  # type: ignore[call-arg]

    patch: Dict[str, Any] = {}
    for k in ["person_names", "taken_at", "location", "latitude", "longitude", "description"]:
        if k in payload_map:
            patch[k] = payload_map.get(k)

    if not patch:
        return await get_photo_enhanced(photo_id)

    # If user supplied location name without coordinates, try Amap POI lookup
    if "location" in patch and (patch.get("latitude") is None or patch.get("longitude") is None):
        loc_str = str(patch.get("location") or "").strip()
        if loc_str:
            resolved_lat, resolved_lng = await _resolve_coords_from_amap(loc_str)
            if resolved_lat is not None and resolved_lng is not None:
                patch["latitude"] = resolved_lat
                patch["longitude"] = resolved_lng

    if "location" in patch or ("latitude" in patch and "longitude" in patch):
        await asyncio.to_thread(
            _write_photo_geo_entry,
            int(photo_id),
            patch.get("location"),
            patch.get("latitude"),
            patch.get("longitude"),
        )

    # Mongo-first patch path.
    if mongodb_available():
        mongo_base = await asyncio.to_thread(get_image_from_mongo, photo_id)
        if mongo_base:
            created_at = mongo_base.get("created_at") or datetime.utcnow()
            updated_at = mongo_base.get("updated_at") or datetime.utcnow()
            photo_base = {
                "filename": str(mongo_base.get("filename") or ""),
                "relative_path": str(mongo_base.get("relative_path") or ""),
                "mime_type": mongo_base.get("mime_type", None),
                "filesize": mongo_base.get("filesize", None),
                "description": mongo_base.get("img_description", None),
                "created_at": created_at,
                "updated_at": updated_at,
            }

            await asyncio.to_thread(
                patch_enhanced,
                img_id=int(photo_id),
                base_photo=photo_base,
                patch=patch,
            )

            return await get_photo_enhanced(photo_id)

        if MONGODB_ONLY_READS:
            raise HTTPException(
                status_code=404,
                detail="Photo not found in MongoDB (MONGODB_ONLY_READS is enabled).",
            )

    # Fallback SQLite patch path (legacy mode).
    with get_session() as session:
        photo = session.get(Photo, photo_id)
        if not photo:
            raise HTTPException(status_code=404, detail="Photo not found.")

        photo_base = {
            "filename": photo.filename,
            "relative_path": photo.relative_path,
            "mime_type": photo.mime_type,
            "filesize": photo.filesize,
            "description": photo.description,
            "created_at": photo.created_at,
            "updated_at": photo.updated_at,
        }

    await asyncio.to_thread(
        patch_enhanced,
        img_id=int(photo_id),
        base_photo=photo_base,
        patch=patch,
    )

    return await get_photo_enhanced(photo_id)


@app.post("/api/photos/location")
async def batch_set_photo_location(request: BatchPhotoLocationRequest):
    """Batch assign location name and coordinates to gallery photos."""
    ids = list(dict.fromkeys(int(pid) for pid in (request.photo_ids or []) if int(pid) > 0))
    if not ids:
        raise HTTPException(status_code=400, detail="请至少选择一张照片")
    loc_name = (request.location or "").strip()
    lat = request.latitude
    lng = request.longitude
    if loc_name and (lat is None or lng is None):
        r_lat, r_lng = await _resolve_coords_from_amap(loc_name)
        if r_lat is not None and r_lng is not None:
            lat, lng = r_lat, r_lng
    updated = 0
    for pid in ids:
        try:
            await patch_photo_enhanced(
                pid,
                PhotoEnhancedUpdate(location=loc_name, latitude=lat, longitude=lng),
            )
            updated += 1
        except HTTPException:
            continue
    return {"updated": updated, "location": loc_name, "latitude": lat, "longitude": lng}


@app.delete("/api/photos/{photo_id}")
async def delete_photo(photo_id: int):
    """Delete a photo and its file."""
    if mongodb_available():
        doc = await asyncio.to_thread(get_image_from_mongo, photo_id)
        if not doc:
            raise HTTPException(status_code=404, detail="Photo not found in MongoDB.")

        relative_path = doc.get("relative_path") or ""
        if str(relative_path).strip():
            delete_photo_file(str(relative_path))

        await asyncio.to_thread(delete_image_from_mongo, photo_id)

    if USE_SQLITE:
        # Best-effort: keep sqlite table in sync (only if sqlite is enabled).
        with get_session() as session:
            photo = session.get(Photo, photo_id)
            if photo:
                delete_photo_file(photo.relative_path)
                session.delete(photo)
                session.commit()

    return {"status": "ok"}


# UPDATED: Endpoint now handles batch enrollment of multiple people.
@app.post("/api/add-person")
async def add_person_endpoint(request: BatchEnrollmentRequest, background_tasks: BackgroundTasks):
    """
    Accepts a batch of people and their images, copies them to the
    enrollment directory, and then triggers the background enrollment task.
    """
    from enrollment_logic import update_encodings
    newly_created_dirs = []
    try:
        for person_data in request.people_to_enroll:
            person_name = person_data.person_name
            # Sanitize person_name to create a valid directory name
            sanitized_name = "".join(c for c in person_name if c.isalnum() or c in (' ', '_', '-')).rstrip()
            if not sanitized_name:
                raise HTTPException(status_code=400, detail=f"Invalid person name provided: {person_name}")

            person_dir = os.path.join(ENROLLMENT_FOLDER, sanitized_name)
            os.makedirs(person_dir, exist_ok=True)
            newly_created_dirs.append(person_dir)

            for image_path in person_data.image_paths:
                if os.path.exists(image_path):
                    shutil.copy(image_path, person_dir)
                else:
                    # Log a warning but don't stop the whole batch
                    print(f"Warning: Image path not found, skipping: {image_path}")

        # Start the background task, passing the list of directories to be cleaned up on abort.
        background_tasks.add_task(run_enrollment_task, newly_created_dirs)

        return {"message": "Batch enrollment process started successfully."}
    except Exception as e:
        # If setup fails, clean up any directories that were created
        for d in newly_created_dirs:
            if os.path.isdir(d):
                shutil.rmtree(d)
        raise HTTPException(status_code=500, detail=f"Failed to prepare for enrollment: {e}")


@app.post("/api/enrollment/upload-person")
async def upload_person_for_enrollment(
    background_tasks: BackgroundTasks,
    person_name: str = Form(...),
    images: List[UploadFile] = File(...),
):
    """
    移动端专用的人脸录入接口：

    - 通过 multipart/form-data 上传若干张图片
    - 将图片保存到 ENROLLMENT_FOLDER/<person_name> 目录下
    - 触发异步的 AI 录入任务（update_encodings）
    """
    newly_created_dirs: List[str] = []
    try:
        # 与批量接口保持一致的姓名清洗规则
        sanitized_name = "".join(c for c in person_name if c.isalnum() or c in (' ', '_', '-')).rstrip()
        if not sanitized_name:
            raise HTTPException(status_code=400, detail=f"Invalid person name provided: {person_name}")

        person_dir = os.path.join(ENROLLMENT_FOLDER, sanitized_name)
        os.makedirs(person_dir, exist_ok=True)
        newly_created_dirs.append(person_dir)

        if not images:
            raise HTTPException(status_code=400, detail="No images were uploaded for enrollment.")

        for upload in images:
            filename = upload.filename or "image.jpg"
            # 简单防御：避免路径穿越
            filename = os.path.basename(filename)
            target_path = os.path.join(person_dir, filename)

            with open(target_path, "wb") as f:
                content = await upload.read()
                f.write(content)

        # 触发后台录入任务
        background_tasks.add_task(run_enrollment_task, newly_created_dirs)

        return {"message": f"Upload received for '{sanitized_name}'. Enrollment started."}
    except HTTPException:
        # 直接抛出上面的 HTTPException
        raise
    except Exception as e:
        for d in newly_created_dirs:
            if os.path.isdir(d):
                shutil.rmtree(d, ignore_errors=True)
        raise HTTPException(status_code=500, detail=f"Failed to upload enrollment images: {e}")


# --- DeepSeek Chat Completions (OpenAI 兼容) ---
DEEPSEEK_BASE_URL = os.getenv("DEEPSEEK_BASE_URL", "https://api.deepseek.com").rstrip("/")
if DEEPSEEK_BASE_URL.endswith("/v1"):
    DEEPSEEK_BASE_URL = DEEPSEEK_BASE_URL[:-3]
DEEPSEEK_CHAT_MODEL = os.getenv("DEEPSEEK_CHAT_MODEL", "deepseek-flash").strip()
# Keep older local .env files working without requiring the user to edit the key/config.
if DEEPSEEK_CHAT_MODEL in {"deepseek-chat", "deepseek-reasoner"}:
    DEEPSEEK_CHAT_MODEL = "deepseek-flash"
# 视觉模型，用于多图描述提取（看图）
# 阿里开源的最新视觉大模型，识别极其精准
DEEPSEEK_VISION_MODEL = os.getenv("DEEPSEEK_VISION_MODEL", "deepseek-flash")

VISION_SYSTEM_PROMPT = (
    "你是一个敏锐的观察者。请用一到两句连贯的纯中文句子描述照片中的场景、人物状态、环境氛围与光线。"
    "严禁使用任何 Markdown 符号（如 **、*、#、`、- 等），也不要输出“光线与天气”之类的分节标题，直接输出纯文本内容。"
)

STORY_SYSTEM_PROMPT = """你是一个顶级的内容创作者和散文作家。
你的任务是根据【用户指令】创作或润色文章。

【绝对规则】：
1. 你必须将【照片细节】作为你创作的核心事实依据。请将照片中提到的环境、光线、物品、人物动作等视觉元素，巧妙且具象地融入到你的字里行间，让读者产生强烈的画面感。
2. 如果用户提供了【当前已有草稿】，请保留原作者的核心情感和意图，但必须把【照片细节】作为新的补充信息交织进去。
3. 不要像机器一样罗列元素，要用充满情绪价值的文学语言包装它们（例如日记、游记或散文风格）。
4. 严禁输出任何 Markdown 格式符号（如 **、*、#、`、- 等），也不要写分节小标题或“这是一篇为您撰写的文章”等废话前后缀，只输出自然流畅的纯文本段落。"""

_NO_MARKDOWN_RULE = "严禁使用任何 Markdown 格式符号（严禁出现 **、*、#、`、- 列表符号），不要输出“**光线与天气**”之类的加粗小标题，只输出自然流畅的纯文本。"

_PERSONALITY_PROFILES: Dict[str, Dict[str, Any]] = {
    "gentle": {
        "label": "温柔治愈",
        "chat": "你的性格温柔细腻、富有共情力，像贴心温暖的老友，语气温柔柔和但真诚克制。",
        "story": "文风偏向温柔治愈的日常散文，善用细腻柔和的光影与情绪描写。",
        "caption": "语气温柔治愈，捕捉细微情绪与温暖光影。",
        "video_effect": "warm",
        "video_duration": 3.5,
        "video_style": "色调温暖柔和（prefer warm），镜头节奏舒缓（约3.5秒），片头和字幕诗意温柔。",
    },
    "humorous": {
        "label": "幽默风趣",
        "chat": "你的性格幽默风趣、机智接地气，回答轻松活泼，偶尔带点恰到好处的小俏皮或生活梗。",
        "story": "文风生动活泼、接地气带点机智幽默，充满生活烟火气。",
        "caption": "语气轻松俏皮、有趣且有生活感。",
        "video_effect": "bright",
        "video_duration": 2.2,
        "video_style": "画面明快通透（prefer bright），镜头节奏轻快利落（约2.2秒），字幕俏皮有趣。",
    },
    "literary": {
        "label": "文艺电影",
        "chat": "你的性格文艺克制、讲究留白与审美，语言有散文质感与电影感。",
        "story": "文风像电影独白或文艺游记，重意境、留白与胶片质感。",
        "caption": "语气克制诗意，富有电影台词感与留白。",
        "video_effect": "retro",
        "video_duration": 4.0,
        "video_style": "优先胶片复古或黑白质感（prefer retro/black_white），从容留白节奏（约4.0秒），电影感短句字幕。",
    },
    "concise": {
        "label": "干练极简",
        "chat": "你的性格干练高效、直奔重点，条理清晰不拖泥带水。",
        "story": "文风简洁凝练、纪实克制，去掉多余修饰，保留关键画面。",
        "caption": "语气简练纪实，用最少的话点出画面重点。",
        "video_effect": "original",
        "video_duration": 2.0,
        "video_style": "保留原片通透真实质感（prefer original），剪辑节奏紧凑利落（约2.0秒），极简短标题。",
    },
}


def _get_personality_profile(personality: Optional[str]) -> Dict[str, Any]:
    key = (personality or "gentle").strip().lower()
    return _PERSONALITY_PROFILES.get(key, _PERSONALITY_PROFILES["gentle"])


def _clean_ai_plain_text(text: str) -> str:
    """Strip Markdown bold/italic/headings and boilerplate '**光线与天气**' section labels."""
    if not text:
        return ""
    lines: List[str] = []
    for raw_line in str(text).replace("\r\n", "\n").split("\n"):
        line = raw_line.strip()
        # Drop pure markdown bold header lines like "**光线与天气**" or "### 环境氛围"
        if re.fullmatch(r"(?:\*\*|__|\*|#{1,6}\s*)[一-龥A-Za-z0-9\s/·：:]{1,20}(?:\*\*|__|\*)?", line):
            if re.match(r"^(?:\*\*|__|#{1,6})", line):
                continue
        # Remove leading markdown heading / bullet markers
        line = re.sub(r"^\s*#{1,6}\s+", "", line)
        line = re.sub(r"^\s*[\*\-•]\s+", "", line)
        # Remove inline **bold**, __bold__, *italic*, `code`
        line = re.sub(r"\*\*(.+?)\*\*", r"\1", line)
        line = re.sub(r"__(.+?)__", r"\1", line)
        line = re.sub(r"\*(.+?)\*", r"\1", line)
        line = line.replace("**", "").replace("*", "").replace("`", "")
        if line:
            lines.append(line)
    cleaned = "\n".join(lines).strip()
    return re.sub(r"\n{3,}", "\n\n", cleaned)


def _call_deepseek_vision(
    image_data_url: str,
    api_key: str,
    prompt: str = "请描述这张照片。",
    system_prompt: str = VISION_SYSTEM_PROMPT,
) -> str:
    """同步调用 DeepSeek chat/completions（视觉模型），传入单张图片 Data URL，返回描述文本。"""
    import urllib.request
    import urllib.error
    # DeepSeek Flash defaults to thinking mode. Vision and short copy tasks need
    # the final text directly; disabling thinking avoids empty content when a
    # caller expects a concise caption/description.
    if image_data_url.startswith("data:"):
        try:
            header, encoded = image_data_url.split(",", 1)
            mime = header[5:].split(";", 1)[0].lower()
            image_bytes = base64.b64decode(encoded)
            image_data_url = _normalize_vision_image(image_bytes, mime)
        except HTTPException:
            raise
        except Exception as exc:
            raise HTTPException(status_code=422, detail=f"无法读取或转换照片格式：{exc}") from exc

    # OpenAI 兼容格式：content 为数组，包含 image_url + text。
    messages = [
        {"role": "system", "content": system_prompt},
        {
            "role": "user",
            "content": [
                {"type": "image_url", "image_url": {"url": image_data_url, "detail": "high"}},
                {"type": "text", "text": prompt},
            ],
        },
    ]

    req_body = json.dumps({
        "model": DEEPSEEK_VISION_MODEL,
        "messages": messages,
        "max_tokens": 1024,
        "temperature": 0.3,
        "thinking": {"type": "disabled"},
    }).encode("utf-8")
    req = urllib.request.Request(
        f"{DEEPSEEK_BASE_URL}/chat/completions",
        data=req_body,
        headers={
            "Content-Type": "application/json",
            "Authorization": f"Bearer {api_key}",
        },
        method="POST",
    )
    try:
        with urllib.request.urlopen(req, timeout=60) as resp:
            data = json.loads(resp.read().decode("utf-8"))
    except urllib.error.HTTPError as e:
        body = e.read().decode("utf-8") if e.fp else ""
        logger.error(f"DeepSeek Vision API HTTPError: {body or str(e)}")
        raise HTTPException(status_code=500, detail=f"DeepSeek Vision API 错误: {body or str(e)}")
    except Exception as e:
        raise HTTPException(status_code=500, detail=f"DeepSeek Vision 请求失败（如网络错误）: {e}")
    choices = data.get("choices") or []
    if not choices:
        raise HTTPException(status_code=500, detail="DeepSeek Vision 未返回有效内容。")
    message = choices[0].get("message") or {}
    content = message.get("content") or ""
    if isinstance(content, list):
        content = "".join(
            str(part.get("text") or "") for part in content if isinstance(part, dict)
        )
    content = str(content).strip()
    if not content:
        raise HTTPException(status_code=502, detail="DeepSeek 视觉模型返回了空描述。")
    return content


def _call_deepseek_chat(
    messages: List[Dict],
    api_key: str,
    response_format: Optional[Dict[str, str]] = None,
) -> str:
    """同步调用 DeepSeek chat/completions，返回 assistant 的 content。"""
    import urllib.request
    import urllib.error
    import socket
    request_body: Dict[str, Any] = {
        "model": DEEPSEEK_CHAT_MODEL,
        "messages": messages,
        "max_tokens": 2048,
        "temperature": 0.7,
        "thinking": {"type": "disabled"},
    }
    if response_format:
        request_body["response_format"] = response_format
    req_body = json.dumps(request_body).encode("utf-8")
    req = urllib.request.Request(
        f"{DEEPSEEK_BASE_URL}/chat/completions",
        data=req_body,
        headers={
            "Content-Type": "application/json",
            "Authorization": f"Bearer {api_key}",
        },
        method="POST",
    )
    try:
        with urllib.request.urlopen(req, timeout=60) as resp:
            raw = resp.read()
            text = raw.decode("utf-8", errors="replace")
            try:
                data = json.loads(text)
            except json.JSONDecodeError as je:
                logger.error(
                    f"DeepSeek chat JSON decode failed: status={getattr(resp, 'status', None)} body={text}",
                    exc_info=True,
                )
                raise HTTPException(
                    status_code=502,
                    detail="DeepSeek chat 返回非 JSON 响应（详见后端日志）",
                )
    except urllib.error.HTTPError as e:
        body = ""
        try:
            body = e.read().decode("utf-8", errors="replace") if getattr(e, "fp", None) else ""
        except Exception:
            body = ""
        logger.error(
            f"DeepSeek chat HTTPError: status={getattr(e, 'code', None)}, body={body}",
            exc_info=True,
        )
        raise HTTPException(
            status_code=502,
            detail=f"DeepSeek chat HTTPError: status={getattr(e, 'code', None)}（详见后端日志）",
        )
    except HTTPException:
        raise
    except (urllib.error.URLError, socket.timeout) as e:
        logger.error(f"DeepSeek chat network error: {e}", exc_info=True)
        raise HTTPException(status_code=502, detail="DeepSeek chat 网络错误/超时（详见后端日志）")
    except Exception as e:
        logger.error(f"DeepSeek chat unexpected error: {e}", exc_info=True)
        raise HTTPException(status_code=500, detail="DeepSeek chat 调用异常（详见后端日志）")
    choices = data.get("choices") or []
    if not choices:
        logger.error(f"DeepSeek returned no choices. raw={json.dumps(data, ensure_ascii=False)[:2000]}")
        raise HTTPException(status_code=502, detail="DeepSeek returned no choices（详见后端日志）")
    message = choices[0].get("message") or {}
    content = message.get("content") or ""
    if isinstance(content, list):
        content = "".join(
            str(part.get("text") or "") for part in content if isinstance(part, dict)
        )
    content = str(content).strip()
    if not content:
        finish_reason = choices[0].get("finish_reason") or "unknown"
        logger.error("DeepSeek returned empty content; finish_reason=%s", finish_reason)
        raise HTTPException(
            status_code=502,
            detail=f"DeepSeek 没有生成文案（结束原因：{finish_reason}），请重试。",
        )
    return content


def _normalize_vision_image(image_bytes: bytes, mime_type: str) -> str:
    """Resize/normalize images to a compact format supported by DeepSeek Vision."""
    from io import BytesIO

    try:
        from PIL import Image, ImageOps
        with Image.open(BytesIO(image_bytes)) as opened:
            image = ImageOps.exif_transpose(opened).convert("RGB")
            resampling = getattr(Image, "Resampling", Image)
            image.thumbnail((2048, 2048), resampling.LANCZOS)
            encoded = BytesIO()
            image.save(encoded, format="JPEG", quality=86, optimize=True)
            return "data:image/jpeg;base64," + base64.b64encode(encoded.getvalue()).decode("ascii")
    except Exception as exc:
        supported = {"image/jpeg", "image/png", "image/gif", "image/webp"}
        if mime_type.lower() not in supported:
            raise HTTPException(
                status_code=422,
                detail=f"照片格式 {mime_type or '未知'} 无法读取，请转换为 JPG 或 PNG。",
            ) from exc
        if len(image_bytes) > 30 * 1024 * 1024:
            raise HTTPException(status_code=413, detail="照片超过 AI 识图大小限制。") from exc
        return f"data:{mime_type};base64," + base64.b64encode(image_bytes).decode("ascii")


async def _ensure_photo_description(photo_id: int, doc: Dict[str, Any], api_key: str) -> str:
    """Return a cached photo description or generate and persist one with DeepSeek Vision."""
    description = _clean_ai_plain_text(str(doc.get("img_description") or doc.get("description") or "").strip())
    if description:
        return description
    relative_path = str(doc.get("relative_path") or "").strip()
    if not relative_path:
        raise HTTPException(
            status_code=404,
            detail=f"照片 {photo_id} 不在图库索引中，请重新上传照片后再试。",
        )
    image_path = _build_photo_path(relative_path)
    if not image_path.is_file():
        raise HTTPException(status_code=404, detail=f"照片 {photo_id} 的原文件不存在。")
    raw_image = await asyncio.to_thread(image_path.read_bytes)
    mime_type = str(doc.get("mime_type") or "image/jpeg")
    image_url = _normalize_vision_image(raw_image, mime_type)
    description = await asyncio.to_thread(
        _call_deepseek_vision,
        image_url,
        api_key,
        "请准确描述照片中可见的场景、物品、人物动作和氛围，细节不清时不要猜测。只输出一至两句客观纯中文描述，禁止使用星号或小标题。",
    )
    description = _clean_ai_plain_text(description)
    await asyncio.to_thread(
        patch_enhanced,
        img_id=photo_id,
        base_photo={
            "filename": doc.get("filename") or image_path.name,
            "relative_path": relative_path,
            "mime_type": mime_type,
            "filesize": doc.get("filesize") or len(raw_image),
            "created_at": doc.get("created_at") or datetime.utcnow(),
            "updated_at": doc.get("updated_at") or datetime.utcnow(),
            "description": None,
        },
        patch={"description": description},
    )
    sidecar = {
        "photo_id": photo_id,
        "filename": doc.get("filename") or image_path.name,
        "relative_path": relative_path,
        "url": f"/api/photos/{photo_id}/file",
        "description": description,
        "generated_at": datetime.utcnow().isoformat(),
        "provider": "deepseek",
        "model": DEEPSEEK_VISION_MODEL,
    }
    sidecar_path = image_path.with_suffix(".json")
    temp_path = sidecar_path.with_suffix(".json.tmp")
    await asyncio.to_thread(
        temp_path.write_text,
        json.dumps(sidecar, ensure_ascii=False, indent=2),
        encoding="utf-8",
    )
    await asyncio.to_thread(os.replace, temp_path, sidecar_path)
    return description


def _resolve_photo_doc(photo_id: int) -> Optional[Dict[str, Any]]:
    """Fetch a photo record from MongoDB first, falling back to SQLite."""
    if mongodb_available():
        doc = get_image_from_mongo(photo_id)
        if doc and doc.get("relative_path"):
            return doc
    if not MONGODB_ONLY_READS:
        with get_session() as session:
            photo = session.get(Photo, photo_id)
            if photo and photo.relative_path:
                return {
                    "img_id": str(photo.id),
                    "filename": photo.filename,
                    "relative_path": photo.relative_path,
                    "mime_type": photo.mime_type,
                    "filesize": photo.filesize,
                    "description": photo.description,
                    "img_description": photo.description,
                    "created_at": photo.created_at,
                    "updated_at": photo.updated_at,
                }
    return None


def _extract_requested_count(text: str, default: int = 8) -> int:
    """Parse requested item count such as '3张' or '五张' from user query."""
    t = (text or "").strip()
    if not t:
        return default
    cn_nums = {
        "一": 1, "两": 2, "二": 2, "三": 3, "四": 4, "五": 5,
        "六": 6, "七": 7, "八": 8, "九": 9, "十": 10,
    }
    m = re.search(r"(\d{1,2})\s*(?:张|个|幅|枚|段|条)", t)
    if m:
        return max(1, min(int(m.group(1)), 20))
    m_cn = re.search(r"([一两二三四五六七八九十])\s*(?:张|个|幅|枚|段|条)", t)
    if m_cn:
        return cn_nums.get(m_cn.group(1), default)
    return default


def _looks_like_auto_video(text: str) -> bool:
    t = (text or "").strip().lower()
    if not t:
        return False
    return bool(
        re.search(
            r"剪辑|剪成|生片|成片|混剪|自动剪|一键剪|剪视频|做个视频|生成视频|拍成视频|vlog|mv",
            t,
        )
    )


def _looks_like_photo_search(text: str) -> bool:
    t = (text or "").strip().lower()
    if not t:
        return False
    keywords = [
        "找",
        "寻找",
        "搜索",
        "查找",
        "帮我找",
        "给我找",
        "找出",
        "抽取",
        "抽",
        "选出",
        "挑选",
        "挑",
        "筛选",
        "调出",
        "提取",
        "来几张",
        "照片",
        "图片",
        "相片",
        "图库",
        "image",
        "photo",
        "pics",
        "picture",
    ]
    return any(k in t for k in keywords)


def _extract_json_id_list(raw: str) -> List[int]:
    """
    Best-effort extraction of a JSON array of ids from model output.
    Accepts formats like: [1,2,3] or {"ids":[1,2]} or text with a JSON snippet inside.
    """
    s = (raw or "").strip()
    if not s:
        return []

    def _parse(obj: Any) -> List[int]:
        if isinstance(obj, list):
            out: List[int] = []
            for x in obj:
                try:
                    v = int(x)
                    if v > 0:
                        out.append(v)
                except Exception:
                    continue
            return out
        if isinstance(obj, dict):
            for key in ("ids", "img_ids", "image_ids", "photo_ids"):
                if key in obj:
                    return _parse(obj.get(key))
        return []

    try:
        return _parse(json.loads(s))
    except Exception:
        pass

    try:
        import re

        m = re.search(r"\[[\s\S]*?\]", s)
        if m:
            return _parse(json.loads(m.group(0)))
    except Exception:
        pass

    try:
        import re

        m2 = re.search(r"\{[\s\S]*\}", s)
        if m2:
            return _parse(json.loads(m2.group(0)))
    except Exception:
        pass
    return []


async def _list_gallery_search_items(max_scan: int = 20000) -> List[Dict[str, Any]]:
    """List searchable gallery items from MongoDB first, falling back to SQLite."""
    all_items: List[Dict[str, Any]] = []
    if mongodb_available():
        offset = 0
        page_size = 2000
        while offset < max_scan:
            page = await asyncio.to_thread(
                list_image_search_items_from_mongo,
                offset=offset,
                limit=page_size,
            )
            if not page:
                break
            all_items.extend(page)
            offset += len(page)
            if len(page) < page_size:
                break
        if all_items or MONGODB_ONLY_READS:
            return all_items

    if not MONGODB_ONLY_READS:
        with get_session() as session:
            rows = session.exec(
                select(Photo).order_by(Photo.created_at.desc()).limit(min(max_scan, 2000))
            ).all()
            for p in rows:
                if p.id is None:
                    continue
                all_items.append(
                    {
                        "img_id": str(p.id),
                        "img_description": p.description,
                        "img_people": [],
                        "img_location": None,
                        "img_time": {"taken_at": p.created_at},
                        "filename": p.filename,
                        "relative_path": p.relative_path,
                        "created_at": p.created_at,
                    }
                )
    return all_items


def _build_smart_search_photo(d: Dict[str, Any], pid: int) -> SmartSearchPhoto:
    desc = d.get("img_description") if isinstance(d, dict) else None
    people = d.get("img_people") if isinstance(d, dict) else None
    loc = d.get("img_location") if isinstance(d, dict) else None
    t = d.get("img_time") if isinstance(d, dict) else None
    taken_at = None
    if isinstance(t, dict):
        v = t.get("taken_at")
        if isinstance(v, datetime):
            taken_at = v
    if taken_at is None and isinstance(d.get("created_at"), datetime):
        taken_at = d.get("created_at")
    loc_name = None
    if isinstance(loc, dict):
        loc_name = str(loc.get("name") or "") if loc.get("name") is not None else None
    person_names: List[str] = []
    if isinstance(people, list):
        person_names = [str(x) for x in people if x is not None]

    return SmartSearchPhoto(
        id=int(pid),
        url=f"/api/photos/{int(pid)}/file",
        description=(str(desc).strip() if desc is not None else None),
        person_names=person_names,
        location=loc_name,
        taken_at=taken_at,
    )


async def _ai_smart_search_photos(
    *,
    user_query: str,
    api_key: str,
    top_k: int = 8,
    max_scan: int = 20000,
) -> List[SmartSearchPhoto]:
    all_items = await _list_gallery_search_items(max_scan=max_scan)
    if not all_items:
        return []

    q = (user_query or "").strip()
    top_k = max(1, min(int(top_k or 8), 20))

    # Direct shortcut for random / latest extraction requests
    if re.search(r"随机|随便|任意", q) and not re.search(r"海|山|猫|狗|夜景|人|吃|花|雪|雨|夕阳|日落", q):
        import random
        pool = list(all_items[:500])
        random.shuffle(pool)
        out: List[SmartSearchPhoto] = []
        for d in pool[:top_k]:
            try:
                pid = int(d.get("img_id"))
            except Exception:
                continue
            out.append(_build_smart_search_photo(d, pid))
        return out

    if re.fullmatch(r".*(?:最新|最近|刚传|新上传).{0,6}(?:照片|图片|相片|图).*", q) and len(q) <= 18:
        out = []
        for d in all_items[:top_k]:
            try:
                pid = int(d.get("img_id"))
            except Exception:
                continue
            out.append(_build_smart_search_photo(d, pid))
        return out

    def _item_text(d: Dict[str, Any]) -> str:
        desc = (d.get("img_description") or "") if isinstance(d, dict) else ""
        people = d.get("img_people") if isinstance(d, dict) else None
        loc = d.get("img_location") if isinstance(d, dict) else None
        loc_name = ""
        if isinstance(loc, dict):
            loc_name = str(loc.get("name") or "")
        ppl = ""
        if isinstance(people, list):
            ppl = " ".join(str(x) for x in people if x is not None)
        fn = str(d.get("filename") or "")
        return " ".join(x for x in [str(desc), ppl, loc_name, fn] if x)

    # Only pre-filter when gallery is huge; for <= 300 photos let DeepSeek inspect all candidates.
    candidates = all_items
    if len(all_items) > 300:
        q_terms = [t for t in re.split(r"[\s,，。、；;]+", q) if len(t.strip()) >= 2]
        filtered: List[Dict[str, Any]] = []
        if q_terms:
            for d in all_items:
                txt = _item_text(d)
                if txt and any(term in txt for term in q_terms):
                    filtered.append(d)
        candidates = filtered if filtered else all_items[:300]
    candidates = candidates[:1000]

    if not api_key:
        # Fallback keyword match or latest items when DeepSeek key is absent
        matched = [d for d in candidates if any(ch in _item_text(d) for ch in q if len(ch.strip()) > 0)]
        source = matched[:top_k] if matched else candidates[:top_k]
        out = []
        for d in source:
            try:
                pid = int(d.get("img_id"))
            except Exception:
                continue
            out.append(_build_smart_search_photo(d, pid))
        return out

    chunk_size = 80
    chunks: List[List[Dict[str, Any]]] = [
        candidates[i : i + chunk_size] for i in range(0, len(candidates), chunk_size)
    ]

    system_prompt = (
        "你是一个智能图库抽图助手。用户会提出抽取/筛选/查找照片的请求（可能包含场景、人物、地点、时间、氛围、数量等要求），"
        "你会在候选图片的【描述文本/人物/地点/拍摄时间/文件名】里挑选最符合要求的图片。\n"
        "输出必须是严格 JSON：只输出一个数组，元素为匹配的 img_id（整数）。不要输出任何额外文字。\n"
        "规则：如果用户指定了数量则尽量满足该数量；如果用户要求偏宽泛（如'适合做vlog的照片'、'好看的风景'），可结合描述与元数据择优挑选；完全不相关才返回 []。\n"
        f"最多返回 {int(top_k)} 个。"
    )

    chosen_ids: List[int] = []
    seen: Set[int] = set()

    for ch in chunks:
        lines: List[str] = []
        for d in ch:
            img_id = d.get("img_id")
            try:
                pid = int(img_id)
            except Exception:
                continue
            desc = str(d.get("img_description") or "").replace("\n", " ").strip()
            people = d.get("img_people")
            ppl = ",".join(str(x) for x in people if x is not None)[:120] if isinstance(people, list) and people else ""
            loc = d.get("img_location")
            loc_name = str(loc.get("name") or "") if isinstance(loc, dict) else ""
            t_info = d.get("img_time")
            taken_val = t_info.get("taken_at") if isinstance(t_info, dict) else d.get("created_at")
            time_str = taken_val.strftime("%Y-%m-%d") if isinstance(taken_val, datetime) else ""
            filename = str(d.get("filename") or "")
            lines.append(
                f"- img_id={pid}; time={time_str}; people={ppl}; location={loc_name}; filename={filename}; desc={desc[:220]}"
            )

        if not lines:
            continue

        user_content = "用户请求：\n" + q + "\n\n候选图片：\n" + "\n".join(lines)
        raw = await asyncio.to_thread(
            _call_deepseek_chat,
            [
                {"role": "system", "content": system_prompt},
                {"role": "user", "content": user_content},
            ],
            api_key,
        )
        ids = _extract_json_id_list(raw)
        for pid in ids:
            if pid not in seen:
                chosen_ids.append(pid)
                seen.add(pid)
            if len(chosen_ids) >= top_k:
                break
        if len(chosen_ids) >= top_k:
            break

    if not chosen_ids:
        return []

    index_by_id: Dict[int, Dict[str, Any]] = {}
    for d in candidates:
        try:
            pid = int(d.get("img_id"))
        except Exception:
            continue
        if pid not in index_by_id:
            index_by_id[pid] = d

    out = []
    for pid in chosen_ids[:top_k]:
        d = index_by_id.get(pid, {})
        out.append(_build_smart_search_photo(d, pid))
    return out


def _fallback_video_plan(
    prompt: str,
    photo_count: int,
    video_count: int,
    personality: Optional[str] = "gentle",
) -> Dict[str, Any]:
    """Deterministic fallback editing plan when AI is unavailable or unconfigured."""
    profile = _get_personality_profile(personality)
    p = (prompt or "").strip()
    effect = str(profile["video_effect"])
    if re.search(r"黑白|灰度|黑白胶片", p):
        effect = "black_white"
    elif re.search(r"复古|怀旧|胶片|老照片", p):
        effect = "retro"
    elif re.search(r"暖|温暖|夕阳|日落|温柔|治愈|日系", p):
        effect = "warm"
    elif re.search(r"冷|清凉|蓝|海|雪|夜", p):
        effect = "cool"
    elif re.search(r"亮|明快|清新|活力|阳光", p):
        effect = "bright"

    photo_duration = float(profile["video_duration"])
    if re.search(r"快|节奏|卡点|动感|短", p):
        photo_duration = 2.0
    elif re.search(r"慢|舒缓|温柔|抒情|电影", p):
        photo_duration = 4.0

    m_sec = re.search(r"每(?:张|段|个镜头)\s*(\d(?:\.\d)?)\s*秒", p)
    if m_sec:
        photo_duration = min(max(float(m_sec.group(1)), 1.5), 6.0)

    mute_original = bool(re.search(r"静音|去原声|关原声|无声", p))
    title = "拾光AI成片"
    m_title = re.search(r"[《「\"]([^》」\"]{2,16})[》」\"]", p)
    if m_title:
        title = m_title.group(1).strip()
    elif re.search(r"海|沙滩|日落", p):
        title = "海风与光影"
    elif re.search(r"旅行|出行|行程|vlog", p, re.I):
        title = "旅途记忆Vlog"
    elif effect == "retro":
        title = "旧时光胶片"
    elif effect == "warm":
        title = "温柔日常"
    elif effect == "bright":
        title = "明快瞬间"

    opening_title = title if (m_title or re.search(r"标题|字幕|片头", p)) else ""
    return {
        "title": title,
        "effect": effect,
        "photo_duration": photo_duration,
        "opening_title": opening_title,
        "captions": [],
        "mute_original": mute_original,
        "summary": f"已按「{profile['label']}」风格整理 {photo_count + video_count} 份素材（色调 {effect}、每段约 {photo_duration:.1f}s）完成一键成片。",
    }


async def _ai_plan_and_render_video(
    *,
    prompt: str,
    photo_ids: List[int],
    video_ids: List[int],
    auto_pick_photos: bool = True,
    max_photos: int = 8,
    quality: str = "1080p",
    personality: Optional[str] = "gentle",
) -> Dict[str, Any]:
    api_key = os.environ.get("DEEPSEEK_API_KEY", "").strip()
    profile = _get_personality_profile(personality)
    clean_photo_ids = list(dict.fromkeys(int(pid) for pid in photo_ids if int(pid) > 0))
    clean_video_ids = list(dict.fromkeys(int(vid) for vid in video_ids if int(vid) > 0))

    picked_photos: List[SmartSearchPhoto] = []
    if not clean_photo_ids and not clean_video_ids and auto_pick_photos:
        picked_photos = await _ai_smart_search_photos(
            user_query=prompt or "精彩生活回忆",
            api_key=api_key,
            top_k=max(1, min(max_photos, 12)),
        )
        if not picked_photos:
            # Fallback to latest gallery photos if semantic search found nothing
            all_items = await _list_gallery_search_items(max_scan=200)
            for d in all_items[:max(1, min(max_photos, 8))]:
                try:
                    pid = int(d.get("img_id"))
                except Exception:
                    continue
                picked_photos.append(_build_smart_search_photo(d, pid))
        clean_photo_ids = [p.id for p in picked_photos]

    if not clean_photo_ids and not clean_video_ids:
        all_videos = await memoir_videos_list()
        if all_videos:
            clean_video_ids = [int(v["id"]) for v in all_videos[:4] if v.get("id")]

    if not clean_photo_ids and not clean_video_ids:
        raise HTTPException(status_code=400, detail="图库暂无可用照片或视频素材，请先上传后再试")

    # Collect metadata for AI director planning
    photo_facts: List[Dict[str, Any]] = []
    if clean_photo_ids:
        docs = await asyncio.to_thread(get_enhanced_docs, clean_photo_ids) if mongodb_available() else {}
        for pid in clean_photo_ids:
            doc = (docs.get(str(pid), {}) if isinstance(docs, dict) else {}) or (_resolve_photo_doc(pid) or {})
            desc = str(doc.get("img_description") or doc.get("description") or "").strip()
            if not desc and api_key and len(clean_photo_ids) <= 8:
                try:
                    desc = await _ensure_photo_description(pid, doc, api_key)
                except Exception:
                    desc = str(doc.get("filename") or f"照片{pid}")
            loc = doc.get("img_location")
            loc_name = str(loc.get("name") or "") if isinstance(loc, dict) else ""
            photo_facts.append({"photo_id": pid, "desc": desc[:140], "location": loc_name})
            if not any(p.id == pid for p in picked_photos):
                picked_photos.append(
                    SmartSearchPhoto(
                        id=pid,
                        url=f"/api/photos/{pid}/file",
                        description=desc or None,
                        location=loc_name or None,
                    )
                )

    all_library_videos = await memoir_videos_list()
    video_by_id = {int(v["id"]): v for v in all_library_videos if v.get("id") is not None}
    video_facts: List[Dict[str, Any]] = []
    valid_video_ids: List[int] = []
    for vid in clean_video_ids:
        v = video_by_id.get(vid)
        if v:
            valid_video_ids.append(vid)
            video_facts.append({"video_id": vid, "filename": v.get("filename", ""), "duration": float(v.get("duration") or 3.0)})
    clean_video_ids = valid_video_ids

    plan = _fallback_video_plan(prompt, len(clean_photo_ids), len(clean_video_ids), personality=personality)
    if api_key:
        try:
            director_prompt = (
                "你是专业短视频AI导演，根据用户要求、助手性格偏好与素材清单生成剪辑方案。\n"
                f"当前助手性格「{profile['label']}」的剪辑审美偏好：{profile['video_style']}\n"
                "如果用户要求未指定具体滤镜或节奏，优先贴合该性格的审美偏好。\n"
                "必须输出严格 JSON 对象，字段如下：\n"
                "{\n"
                '  "title": "4到12个汉字的中文成片名称（不含扩展名与标点）",\n'
                '  "effect": "original|warm|cool|retro|bright|black_white 之一",\n'
                '  "photo_duration": 2.0到5.0之间的浮点数,\n'
                '  "opening_title": "可选片头短标题，不超过12字，不需要可为空字符串",\n'
                '  "captions": [{"index": 0, "text": "可选简短字幕<=12字，风格贴合助手性格"}],\n'
                '  "mute_original": false,\n'
                '  "summary": "一句简洁纯文本中文说明剪辑思路与风格（禁用星号或Markdown符号）"\n'
                "}"
            )
            user_brief = (
                f"用户要求：{prompt or '自然流畅的回忆短片'}\n"
                f"照片素材：{json.dumps(photo_facts, ensure_ascii=False)}\n"
                f"视频素材：{json.dumps(video_facts, ensure_ascii=False)}"
            )
            raw_plan = await asyncio.to_thread(
                _call_deepseek_chat,
                [
                    {"role": "system", "content": director_prompt},
                    {"role": "user", "content": user_brief},
                ],
                api_key,
                {"type": "json_object"},
            )
            parsed = json.loads(raw_plan)
            if isinstance(parsed, dict):
                eff = str(parsed.get("effect") or plan["effect"]).strip()
                if eff in {"original", "warm", "cool", "retro", "bright", "black_white"}:
                    plan["effect"] = eff
                dur = parsed.get("photo_duration")
                if isinstance(dur, (int, float)):
                    plan["photo_duration"] = min(max(float(dur), 1.8), 5.5)
                if isinstance(parsed.get("title"), str) and parsed["title"].strip():
                    plan["title"] = parsed["title"].strip()[:24]
                if isinstance(parsed.get("opening_title"), str):
                    plan["opening_title"] = parsed["opening_title"].strip()[:20]
                if isinstance(parsed.get("captions"), list):
                    plan["captions"] = parsed["captions"][:6]
                if isinstance(parsed.get("mute_original"), bool):
                    plan["mute_original"] = parsed["mute_original"]
                if isinstance(parsed.get("summary"), str) and parsed["summary"].strip():
                    plan["summary"] = parsed["summary"].strip()
        except Exception as exc:
            logger.warning("AI video director fallback used: %s", exc)

    effect = str(plan["effect"])
    photo_duration = float(plan["photo_duration"])
    mute_original = bool(plan["mute_original"])

    planned_clips: List[Dict[str, Any]] = []
    source_video_items: List[Dict[str, Any]] = []

    if clean_photo_ids:
        converted = await memoir_videos_from_photos(
            {"photo_ids": clean_photo_ids, "duration": photo_duration, "motion": True, "hidden": True}
        )
        for v in converted.get("added", []):
            dur = float(v.get("duration") or photo_duration)
            source_video_items.append(v)
            planned_clips.append({
                "video_id": int(v["id"]),
                "start": 0.0,
                "end": dur,
                "effect": effect,
                "mute": True,
                "video": v,
            })

    for vid in clean_video_ids:
        v = video_by_id.get(vid)
        if not v:
            continue
        dur = float(v.get("duration") or 0)
        if dur <= 0:
            dur = _video_duration_seconds(VIDEOS_DIR / Path(str(v.get("stored", ""))).name) or 4.0
        end_t = min(dur, 8.0) if len(clean_video_ids) > 1 or clean_photo_ids else min(dur, 18.0)
        if end_t <= 0.2:
            end_t = max(dur, 1.0)
        source_video_items.append(v)
        planned_clips.append({
            "video_id": vid,
            "start": 0.0,
            "end": end_t,
            "effect": effect,
            "mute": mute_original,
            "video": v,
        })

    if not planned_clips:
        raise HTTPException(status_code=400, detail="未能生成有效时间轴片段")

    overlays: List[Dict[str, Any]] = []
    cursor = 0.0
    clip_ranges: List[tuple[float, float]] = []
    for c in planned_clips:
        seg_len = float(c["end"]) - float(c["start"])
        clip_ranges.append((cursor, cursor + seg_len))
        cursor += seg_len

    opening = str(plan.get("opening_title") or "").strip()
    if opening and cursor > 0.5:
        overlays.append({
            "type": "text",
            "text": opening,
            "start": 0.15,
            "end": min(cursor, 2.8),
            "x": 0.5,
            "y": 0.48,
            "style": "highlight",
        })

    for cap in plan.get("captions") or []:
        if not isinstance(cap, dict):
            continue
        txt = str(cap.get("text") or "").strip()[:18]
        if not txt:
            continue
        try:
            idx = int(cap.get("index", 0))
        except Exception:
            continue
        if 0 <= idx < len(clip_ranges):
            s_t, e_t = clip_ranges[idx]
            if e_t - s_t >= 0.8:
                overlays.append({
                    "type": "text",
                    "text": txt,
                    "start": round(s_t + 0.2, 2),
                    "end": round(max(s_t + 0.7, e_t - 0.15), 2),
                    "x": 0.5,
                    "y": 0.84,
                    "style": "subtitle",
                })

    clean_title = re.sub(r"[<>:/\\|?*\x00-\x1f\"'`《》]", "", str(plan.get("title") or "拾光AI成片")).strip() or "拾光AI成片"
    render_clips = [
        {
            "video_id": c["video_id"],
            "start": c["start"],
            "end": c["end"],
            "effect": c["effect"],
            "mute": c["mute"],
        }
        for c in planned_clips
    ]
    rendered = await memoir_video_render_project(
        {
            "clips": render_clips,
            "overlays": overlays,
            "quality": quality,
            "mute_original": mute_original,
            "filename": f"{clean_title}.mp4",
        }
    )
    return {
        "video": rendered,
        "clips": planned_clips,
        "overlays": overlays,
        "effect": effect,
        "summary": str(plan.get("summary") or f"已生成《{clean_title}》"),
        "photos": [p.model_dump() if hasattr(p, "model_dump") else p for p in picked_photos],
    }


@app.post("/api/ai/chat")
async def ai_chat(request: AIChatRequest) -> AIChatResponse:
    """
    代理到 DeepSeek 的 chat/completions，用于 AI 助手对话。
    支持：图库抽图、照片视觉问答/调色、以及结合照片/视频素材的一键 AI 成片。
    """
    api_key = os.environ.get("DEEPSEEK_API_KEY", "").strip()
    messages = [{"role": m.role, "content": m.content} for m in request.messages]

    latest_user_text = ""
    for m in reversed(request.messages or []):
        if (m.role or "").lower() == "user":
            latest_user_text = m.content or ""
            break

    photo_ids = list(dict.fromkeys(int(pid) for pid in (request.photo_ids or []) if int(pid) > 0))
    video_ids = list(dict.fromkeys(int(vid) for vid in (request.video_ids or []) if int(vid) > 0))
    personality = (request.personality or "gentle").strip().lower()
    profile = _get_personality_profile(personality)

    # 1) AI one-click video generation (with attached materials OR auto-extracting from gallery)
    if _looks_like_auto_video(latest_user_text):
        try:
            requested_count = _extract_requested_count(latest_user_text, default=6)
            result = await _ai_plan_and_render_video(
                prompt=latest_user_text,
                photo_ids=photo_ids,
                video_ids=video_ids,
                auto_pick_photos=(not photo_ids and not video_ids),
                max_photos=requested_count,
                quality="1080p",
                personality=personality,
            )
            rendered = result["video"]
            used_photos = [
                SmartSearchPhoto(**p) if isinstance(p, dict) else p
                for p in (result.get("photos") or [])
            ]
            summary = _clean_ai_plain_text(result.get("summary") or f"已按要求生成视频：{rendered['filename']}")
            return AIChatResponse(
                content=f"{summary}\n成片已保存到图库《{rendered['filename']}》，点击下方卡片即可播放预览。",
                photos=used_photos or None,
                video=rendered,
            )
        except HTTPException:
            raise
        except Exception as exc:
            logger.exception("Auto edit failed")
            raise HTTPException(status_code=502, detail=f"AI 一键成片失败：{exc}") from exc

    if not api_key:
        raise HTTPException(
            status_code=503,
            detail="DEEPSEEK_API_KEY is not set. Please set it in the environment or backend config.",
        )

    # 2) Attached photos: filter effects or visual Q&A
    if photo_ids:
        effect_match = next((
            (key, label) for pattern, key, label in [
                (r"黑白|灰度", "black_white", "黑白"),
                (r"复古|怀旧|胶片", "retro", "复古胶片"),
                (r"提亮|变亮|亮一点|曝光", "bright", "提亮"),
                (r"暖色|暖一点|温暖", "warm", "暖色"),
                (r"冷色|冷一点", "cool", "冷色"),
                (r"锐化|清晰|清楚一点", "sharpen", "锐化"),
            ] if re.search(pattern, latest_user_text)
        ), None)
        if effect_match:
            effect, label = effect_match
            effected = await _memoir_apply_photo_effects(photo_ids, effect)
            photos = [SmartSearchPhoto(id=p["id"], url=p["url"]) for p in effected]
            return AIChatResponse(
                content=f"已为你生成 {len(photos)} 张{label}效果照片，并保存到图库。原照片保持不变。",
                photos=photos,
            )
        docs = await asyncio.to_thread(get_enhanced_docs, photo_ids) if mongodb_available() else {}
        descriptions = []
        for pid in photo_ids:
            doc = (docs.get(str(pid), {}) if isinstance(docs, dict) else {}) or (_resolve_photo_doc(pid) or {})
            description = await _ensure_photo_description(pid, doc, api_key)
            descriptions.append(f"照片 {pid}: {description}")
        messages.insert(
            0,
            {
                "role": "system",
                "content": (
                    f"你是拾光照片创作助手。{profile['chat']} {_NO_MARKDOWN_RULE} "
                    "结合用户上传照片的视觉描述回答或生成文案；用户要求做可实现的效果时给出明确建议，不声称已经修改图片。照片事实："
                    + "\n".join(descriptions)
                ),
            },
        )

    # 3) Gallery photo extraction / search
    if not photo_ids and not video_ids and _looks_like_photo_search(latest_user_text):
        try:
            top_k = _extract_requested_count(latest_user_text, default=8)
            photos = await _ai_smart_search_photos(
                user_query=latest_user_text,
                api_key=api_key,
                top_k=top_k,
            )
        except HTTPException:
            raise
        except Exception as e:
            logger.error(f"Smart search failed: {e}", exc_info=True)
            photos = []

        if photos:
            brief_lines: List[str] = []
            for p in photos:
                d = _clean_ai_plain_text((p.description or "").strip())
                if d and len(d) > 48:
                    d = d[:48] + "…"
                brief_lines.append(f"照片#{p.id} {d}".rstrip())
            brief = f"已从图库为你抽取 {len(photos)} 张匹配的照片：\n" + "\n".join(brief_lines)
            return AIChatResponse(content=brief, photos=photos)
        return AIChatResponse(
            content="我在当前图库里没有找到明确匹配的照片，你可以换个关键词再试试。",
            photos=[],
        )

    if request.person_context:
        system_content = (
            f"你是拾光照片创作助手。{profile['chat']} {_NO_MARKDOWN_RULE} "
            f"当前用户正在询问关于「{request.person_context}」这位人物的照片或相关需求，请结合照片整理、人脸识别等场景友好回答。"
        )
    else:
        system_content = (
            f"你是拾光照片创作助手，可以帮用户从图库抽取照片、写照片/视频文案、回答问题，或将素材一键剪辑成视频。"
            f"{profile['chat']} {profile['caption']} {_NO_MARKDOWN_RULE}"
        )
    photo_context = "\n".join(
        str(message.get("content", ""))
        for message in messages
        if message.get("role") == "system"
    )
    if photo_context:
        system_content += "\n" + photo_context
    messages = [{"role": "system", "content": system_content}] + [
        message for message in messages if message.get("role") != "system"
    ]
    try:
        content = await asyncio.to_thread(_call_deepseek_chat, messages, api_key)
    except HTTPException:
        raise
    return AIChatResponse(content=_clean_ai_plain_text(content))


@app.post("/api/ai/generate-story")
async def generate_story(
    user_prompt: str = Form(..., description="用户指令，用于指导故事风格或重点"),
    time_context: str = Form(default="", description="发生时间等时间语境"),
    existing_text: str = Form(default="", description="已有草稿，用于润色或续写"),
    existing_image_ids: str = Form(default="", description="已有照片的 ID 列表，逗号分隔"),
    personality: str = Form(default="gentle", description="助手性格"),
    files: List[UploadFile] = File(default=[], description="多张图片，用于视觉描述"),
):
    """
    两步链式调用：先对多图做 Vision 描述（可选人脸识别），再融合时间与用户指令生成回忆散文。
    返回 JSON: {"generated_text": "..."}。
    异常时返回 500 及清晰错误信息（如无 API key、网络错误）。
    """
    api_key = os.environ.get("DEEPSEEK_API_KEY", "").strip()
    if not api_key:
        raise HTTPException(
            status_code=500,
            detail="DEEPSEEK_API_KEY 未设置，请在环境变量或后端配置中设置。",
        )

    vision_context = ""
    try:
        # Step 1: 多图描述提取 (Vision)
        parts: List[str] = []

        # 1) 新上传的图片 files
        if files:
            for upload in files:
                if not upload.content_type or not upload.content_type.startswith("image/"):
                    continue
                raw = await upload.read()
                if not raw:
                    continue
                mime_type = upload.content_type or "image/jpeg"
                b64_data = base64.b64encode(raw).decode("utf-8")
                image_payload = f"data:{mime_type};base64,{b64_data}"
                try:
                    desc = await asyncio.to_thread(_call_deepseek_vision, image_payload, api_key)
                except HTTPException as he:
                    logger.error(f"Vision API 调用失败（上传图片）: {he.detail}")
                    raise HTTPException(status_code=502, detail=f"照片识别失败：{he.detail}") from he

                filename = upload.filename or "upload"
                parts.append(f"【图】{desc}")

                # 写入同名 JSON 元数据（此处上传图片路径未知，记录在系统临时目录）
                try:
                    meta = {
                        "filename": filename,
                        "description": desc,
                        "time": datetime.utcnow().isoformat(),
                    }
                    tmp_dir = Path(tempfile.gettempdir())
                    json_path = tmp_dir / f"{Path(filename).stem}.json"
                    json_path.write_text(json.dumps(meta, ensure_ascii=False, indent=2), encoding="utf-8")
                    logger.info(f"📸 照片 [{filename}] Vision 描述已生成并写入: {json_path} -> {desc}")
                except Exception as e:
                    logger.error(f"写入上传图片元数据 JSON 失败 [{filename}]: {e}")

        # 2) 依据 existing_image_ids 读取已有照片文件
        ids: List[int] = []
        if existing_image_ids.strip():
            try:
                ids = [int(x) for x in existing_image_ids.split(",") if x.strip().isdigit()]
            except Exception:
                ids = []

        if ids:
            if USE_SQLITE:
                with get_session() as session:
                    photo_rows = session.exec(select(Photo).where(Photo.id.in_(ids))).all()
            else:
                from types import SimpleNamespace

                mongo_docs: Dict[str, Dict[str, Any]] = (
                    await asyncio.to_thread(get_enhanced_docs, ids)
                )
                photo_rows = []
                for pid in ids:
                    d = mongo_docs.get(str(pid))
                    if not d:
                        continue
                    photo_rows.append(
                        SimpleNamespace(
                            id=pid,
                            filename=d.get("filename") or "",
                            relative_path=d.get("relative_path") or "",
                            mime_type=d.get("mime_type") or "image/jpeg",
                        )
                    )

            for photo in photo_rows:
                try:
                    # 核心修复：直接使用全局的 PHOTOS_DIR 拼接 relative_path
                    image_path = (PHOTOS_DIR / photo.relative_path).resolve()
                    
                    if not image_path.is_file():
                        logger.error(f"existing_image_ids 中的文件不存在: {image_path}")
                        continue

                    json_path = image_path.with_suffix(".json")
                    
                    # 检查缓存：如果存在同名 JSON，直接读取并跳过 Vision API
                    if json_path.exists():
                        try:
                            cached = json.loads(json_path.read_text(encoding="utf-8"))
                            cached_desc = (cached.get("description") or "").strip()
                            if cached_desc:
                                logger.info(f"⚡ 命中缓存: 已从 {json_path.name} 读取 [{photo.filename}] 的描述")
                                parts.append(f"【图】{cached_desc}")
                                continue
                        except Exception as e:
                            logger.error(f"读取/解析缓存 JSON 失败，将重新走 Vision [{photo.filename}]: {e}")

                    # 如果没有命中缓存，则重新调用 Vision
                    raw = image_path.read_bytes()
                    if not raw:
                        continue
                    mime_type = photo.mime_type or "image/jpeg"
                    b64_data = base64.b64encode(raw).decode("utf-8")
                    image_payload = f"data:{mime_type};base64,{b64_data}"
                    
                    try:
                        desc = await asyncio.to_thread(_call_deepseek_vision, image_payload, api_key)
                    except HTTPException as he:
                        logger.error(f"Vision API 调用失败（已有图片 ID={photo.id}）: {he.detail}")
                        raise HTTPException(status_code=502, detail=f"照片 {photo.id} 识别失败：{he.detail}") from he

                    parts.append(f"【图】{desc}")

                    # 重新生成并覆盖 JSON 元数据
                    try:
                        meta = {
                            "photo_id": photo.id,
                            "filename": photo.filename,
                            "relative_path": photo.relative_path,
                            "url": f"/api/photos/{photo.id}/file",
                            "description": desc,
                            "generated_at": datetime.utcnow().isoformat(),
                        }
                        json_path.write_text(json.dumps(meta, ensure_ascii=False, indent=2), encoding="utf-8")
                        logger.info(f"📸 缓存未命中，重新生成并写入: {json_path.name}")
                    except Exception as e:
                        logger.error(f"写入图片 JSON 失败 [id={photo.id}]: {e}")
                
                except Exception as e:
                    logger.error(f"处理 existing_image_ids 中的照片失败 [id={getattr(photo, 'id', '?')}]: {e}")

        vision_context = "\n".join(parts) if parts else ""

        logger.info(f"[DEBUG] Vision 解析结果: {vision_context}")

        # Step 2: 语境融合与风格化写作 (Text Generation)
        profile = _get_personality_profile(personality)
        user_message = f"""【发生时间】: {time_context or '未提供'}
【照片细节】: {vision_context or '无'}
【当前已有草稿】: {existing_text or '无'}
【用户指令】: {user_prompt}"""
        messages = [
            {
                "role": "system",
                "content": f"{STORY_SYSTEM_PROMPT}\n当前助手性格「{profile['label']}」的写作要求：{profile['story']} {_NO_MARKDOWN_RULE}",
            },
            {"role": "user", "content": user_message},
        ]
        try:
            content = await asyncio.to_thread(_call_deepseek_chat, messages, api_key)
        except HTTPException as he:
            logger.error(
                f"generate_story failed during chat: status={he.status_code} detail={he.detail}",
                exc_info=True,
            )
            raise HTTPException(status_code=500, detail=f"生成故事失败（详见后端日志）：{he.detail}")
        except Exception as e:
            logger.error(f"generate_story crashed during chat: {e}", exc_info=True)
            raise HTTPException(status_code=500, detail="生成故事失败（详见后端日志）")

        return {"generated_text": _clean_ai_plain_text(content or "")}
    except HTTPException as he:
        logger.error(
            f"generate_story HTTPException: status={he.status_code} detail={he.detail}",
            exc_info=True,
        )
        raise
    except Exception as e:
        logger.error(f"generate_story unexpected error: {e}", exc_info=True)
        raise HTTPException(status_code=500, detail="生成故事时发生未知错误（详见后端日志）")


@app.post("/api/abort-process")
async def abort_process():
    """Sets all cancellation events and sends an immediate confirmation to the UI."""
    print("ABORT REQUEST RECEIVED: Setting cancellation events.")
    for event in cancellation_events.values():
        event.set()
    
    # Immediately send a confirmation back to the UI via the log stream
    # This provides instant feedback that the signal was received.
    update_status_callback({
        "progress": 100, 
        "message": "Abort signal received by backend. Awaiting task termination...", 
        "status": "warning",
        "source": "system" # Use a neutral source
    })
    return {"status": "success", "message": "Abort signal sent to all running tasks."}

@app.get("/api/health")
async def health_check():
    """Simple health check endpoint to verify the server is ready to accept requests."""
    return {"status": "ok"}

@app.get("/api/check-dependencies")
async def check_dependencies():
    """Checks for the presence of optional heavy dependencies like face_recognition."""
    # MODIFIED: Access the variable through the module to get its current state.
    return {"face_recognition_installed": organizer_logic.face_recognition is not None}

@app.get("/api/enrollment-status")
async def get_enrollment_status():
    """Checks if a face encodings file exists and returns the number of enrolled people."""
    if os.path.exists(ENCODINGS_FILE) and os.path.getsize(ENCODINGS_FILE) > 0:
        try:
            _, known_names = load_face_encodings(ENCODINGS_FILE)
            enrolled_count = len(set(known_names))
            return {"is_enrolled": enrolled_count > 0, "enrolled_count": enrolled_count}
        except Exception as e:
            # If file is corrupt or invalid
            print(f"Error reading encodings file: {e}")
            return {"is_enrolled": False, "enrolled_count": 0}
    return {"is_enrolled": False, "enrolled_count": 0}

@app.get("/api/enrolled-faces")
async def get_enrolled_faces():
    """
    Scans the enrollment directory and returns a list of enrolled people
    with the count of their images.
    """
    enrolled_data = []
    if not os.path.isdir(ENROLLMENT_FOLDER):
        return {"enrolled_faces": []}

    try:
        for person_name in os.listdir(ENROLLMENT_FOLDER):
            person_dir = os.path.join(ENROLLMENT_FOLDER, person_name)
            if os.path.isdir(person_dir):
                # Count only files, ignore potential subdirectories
                image_count = len([
                    f for f in os.listdir(person_dir)
                    if os.path.isfile(os.path.join(person_dir, f))
                ])
                enrolled_data.append({"name": person_name, "count": image_count})
        
        # Sort by name for a consistent order in the UI
        enrolled_data.sort(key=lambda x: x['name'].lower())
        return {"enrolled_faces": enrolled_data}
    except Exception as e:
        print(f"Error scanning enrollment folder: {e}")
        raise HTTPException(status_code=500, detail="Failed to retrieve enrolled faces.")


@app.get("/api/enrolled-faces/{person_name}/images")
async def get_enrolled_person_images(person_name: str):
    """
    返回某个已录入人物下所有原始图片的文件名和可访问 URL。
    """
    # 与录入时相同的姓名清洗规则，确保目录一致
    sanitized_name = "".join(c for c in person_name if c.isalnum() or c in (' ', '_', '-')).rstrip()
    target_dir = os.path.join(ENROLLMENT_FOLDER, sanitized_name)

    # 防止路径穿越
    if not os.path.abspath(target_dir).startswith(os.path.abspath(ENROLLMENT_FOLDER)):
        raise HTTPException(status_code=403, detail="Access to this folder is forbidden.")

    if not os.path.isdir(target_dir):
        raise HTTPException(status_code=404, detail=f"Directory for '{person_name}' not found.")

    try:
        files = [
            f for f in os.listdir(target_dir)
            if os.path.isfile(os.path.join(target_dir, f))
        ]
        # 为每个文件生成一个通过后端访问的 URL
        images = [
            {
                "filename": f,
                "url": f"/api/enrollment/image/{sanitized_name}/{f}",
            }
            for f in files
        ]
        return {"images": images}
    except Exception as e:
        print(f"Error listing images for enrolled face '{person_name}': {e}")
        raise HTTPException(status_code=500, detail="Failed to list enrolled images.")


@app.get("/api/enrollment/image/{person_name}/{filename}")
async def get_enrollment_image(person_name: str, filename: str):
    """
    返回某个已录入人物的一张原始图片二进制数据。
    """
    sanitized_name = "".join(c for c in person_name if c.isalnum() or c in (' ', '_', '-')).rstrip()
    safe_filename = os.path.basename(filename)
    target_path = os.path.join(ENROLLMENT_FOLDER, sanitized_name, safe_filename)

    # 防止路径穿越
    if not os.path.abspath(target_path).startswith(os.path.abspath(ENROLLMENT_FOLDER)):
        raise HTTPException(status_code=403, detail="Access to this file is forbidden.")

    if not os.path.exists(target_path) or not os.path.isfile(target_path):
        raise HTTPException(status_code=404, detail="Image file not found.")

    # 简单根据扩展名推断图片类型
    ext = os.path.splitext(safe_filename)[1].lower()
    media_type = "image/jpeg"
    if ext == ".png":
        media_type = "image/png"
    elif ext in {".gif"}:
        media_type = "image/gif"
    elif ext in {".webp"}:
        media_type = "image/webp"

    return FileResponse(target_path, media_type=media_type, filename=safe_filename)

@app.post("/api/validate-path")
async def validate_path(path: str = Body(..., embed=True)):
    """Validates if a given path is an accessible directory."""
    if not path or not os.path.isdir(path):
        raise HTTPException(status_code=404, detail=f"Path not found or is not a directory: {path}")
    return {"status": "ok", "path": path}

@app.get("/api/config/load")
async def load_last_config():
    """Loads the last used configuration from a file."""
    if not LAST_CONFIG_FILE.exists():
        # 没有历史配置时，也返回当前固定图库根目录相关信息，方便前端直接使用。
        paths = resolve_library_paths(str(PHOTOS_DIR))
        return {
            "library_root": str(paths["root"]),
            "source_folder": str(paths["source_folder"]),
            "destination_folder": str(paths["destination_folder"]),
            "ignored_subfolders": [str(paths["system_base"])],
        }
    try:
        with open(LAST_CONFIG_FILE, 'r', encoding='utf-8') as f:
            config = json.load(f)

        # 无论历史配置里是否有 library_root，统一强制使用后端固定图库根目录。
        paths = resolve_library_paths(str(PHOTOS_DIR))
        config["library_root"] = str(paths["root"])
        config["source_folder"] = str(paths["source_folder"])
        config["destination_folder"] = str(paths["destination_folder"])

        ignored = config.get("ignored_subfolders") or []
        if not isinstance(ignored, list):
            ignored = []
        system_dir = str(paths["system_base"])
        if system_dir not in ignored:
            ignored.append(system_dir)
        config["ignored_subfolders"] = ignored

        return config
    except (json.JSONDecodeError, IOError) as e:
        print(f"Error loading last config: {e}")
        raise HTTPException(status_code=500, detail="Failed to load last configuration.")

@app.post("/api/config/save")
async def save_last_config(config: LastConfig):
    """Saves the current configuration to a file."""
    try:
        config_dict = config.dict()

        # 无论前端传什么 library_root，这里都强制写入固定图库根目录，
        # 并规范化 source/destination，同时忽略内部 `.MemoirsCore` 目录。
        paths = resolve_library_paths(str(PHOTOS_DIR))
        config_dict["library_root"] = str(paths["root"])
        config_dict["source_folder"] = str(paths["source_folder"])
        config_dict["destination_folder"] = str(paths["destination_folder"])

        ignored = config_dict.get("ignored_subfolders") or []
        if not isinstance(ignored, list):
            ignored = []
        system_dir = str(paths["system_base"])
        if system_dir not in ignored:
            ignored.append(system_dir)
        config_dict["ignored_subfolders"] = ignored

        with open(LAST_CONFIG_FILE, 'w', encoding='utf-8') as f:
            json.dump(config_dict, f, indent=4)
        return {"status": "success", "message": "Configuration saved."}
    except IOError as e:
        print(f"Error saving last config: {e}")
        raise HTTPException(status_code=500, detail="Failed to save configuration.")

@app.get("/api/presets/paths")
async def get_path_presets():
    """Loads and returns saved source/destination path configurations."""
    if not PATH_PRESETS_FILE.exists():
        return {}
    try:
        with open(PATH_PRESETS_FILE, 'r') as f:
            return json.load(f)
    except (json.JSONDecodeError, IOError):
        return {}

# FIX: Renamed from /api/save-preset and updated logic
@app.post("/api/presets/paths")
async def save_path_preset(preset: PathPreset):
    """Saves or updates a path preset."""
    try:
        presets = await get_path_presets()
        presets[preset.name] = {"source": preset.source, "destination": preset.destination}
        with open(PATH_PRESETS_FILE, 'w') as f:
            json.dump(presets, f, indent=4)
        return {"status": "success", "name": preset.name}
    except IOError:
        raise HTTPException(status_code=500, detail="Failed to save preset file.")

@app.delete("/api/presets/paths/{preset_name}")
async def delete_path_preset(preset_name: str):
    """Deletes a path preset by name."""
    try:
        presets = await get_path_presets()
        if preset_name not in presets:
            raise HTTPException(status_code=404, detail=f"Preset '{preset_name}' not found.")
        del presets[preset_name]
        with open(PATH_PRESETS_FILE, 'w') as f:
            json.dump(presets, f, indent=4)
        return {"status": "success", "message": f"Preset '{preset_name}' deleted."}
    except IOError:
        raise HTTPException(status_code=500, detail="Failed to delete preset.")

@app.post("/api/open-enrolled-folder")
async def open_enrolled_folder(request: OpenEnrolledFolderRequest):
    """Opens the folder for a specific enrolled person."""
    person_name = request.person_name
    
    # Security check to prevent path traversal attacks
    target_dir = os.path.join(ENROLLMENT_FOLDER, person_name)
    if not os.path.abspath(target_dir).startswith(os.path.abspath(ENROLLMENT_FOLDER)):
        raise HTTPException(status_code=403, detail="Access to this folder is forbidden.")

    if not os.path.isdir(target_dir):
        raise HTTPException(status_code=404, detail=f"Directory for '{person_name}' not found.")
    
    try:
        folder_path = os.path.realpath(target_dir)
        if sys.platform == "win32":
            subprocess.run(['explorer', folder_path])
        elif sys.platform == "darwin":
            subprocess.run(["open", folder_path], check=True)
        else:
            subprocess.run(["xdg-open", folder_path], check=True)
        return {"status": "success", "message": f"Opened folder for '{person_name}'."}
    except Exception as e:
        print(f"Error opening enrolled folder: {e}")
        raise HTTPException(status_code=500, detail=f"Failed to open folder: {str(e)}")

@app.post("/api/open-folder")
async def open_folder(request: OpenFolderRequest):
    """Opens a given folder path in the system's file explorer."""
    folder_path = os.path.realpath(request.folder_path)
    if not os.path.isdir(folder_path):
        raise HTTPException(status_code=404, detail=f"Directory not found: {folder_path}")
    try:
        if sys.platform == "win32":
            # FIX: Removed check=True as explorer.exe can return 1 on success.
            subprocess.run(['explorer', folder_path])
        elif sys.platform == "darwin":
            subprocess.run(["open", folder_path], check=True)
        else:
            subprocess.run(["xdg-open", folder_path], check=True)
        return {"status": "success", "message": f"Opened '{os.path.basename(folder_path)}' in file explorer."}
    except Exception as e:
        print(f"Error opening folder: {e}")
        raise HTTPException(status_code=500, detail=f"Failed to open folder via OS command: {str(e)}")

@app.post("/api/delete-enrolled-face")
async def delete_enrolled_face(request: OpenEnrolledFolderRequest):
    """
    Deletes the encoding and folder for a specific enrolled person.
    """
    person_name = request.person_name

    # Security check to prevent path traversal attacks
    target_dir = os.path.join(ENROLLMENT_FOLDER, person_name)
    if not os.path.abspath(target_dir).startswith(os.path.abspath(ENROLLMENT_FOLDER)):
        raise HTTPException(status_code=403, detail="Access to this folder is forbidden.")

    if not os.path.isdir(target_dir):
        raise HTTPException(status_code=404, detail=f"Directory for '{person_name}' not found.")

    try:
        # Remove the person's folder
        shutil.rmtree(target_dir)

        # Update the encodings file
        if os.path.exists(ENCODINGS_FILE):
            with open(ENCODINGS_FILE, "rb") as f:
                data = pickle.load(f)

            encodings = data.get("encodings", [])
            names = data.get("names", [])
            paths = data.get("paths", [])

            # Filter out the person's data
            updated_encodings = [e for e, n in zip(encodings, names) if n != person_name]
            updated_names = [n for n in names if n != person_name]
            updated_paths = [p for p, n in zip(paths, names) if n != person_name]

            # Save the updated encodings file
            with open(ENCODINGS_FILE, "wb") as f:
                pickle.dump({
                    "encodings": updated_encodings,
                    "names": updated_names,
                    "paths": updated_paths
                }, f)

        return {"status": "success", "message": f"Successfully deleted '{person_name}'."}  
    except Exception as e:
        print(f"Error deleting enrolled face: {e}")
        raise HTTPException(status_code=500, detail=f"Failed to delete '{person_name}': {str(e)}")


@app.post("/api/delete-enrolled-images")
async def delete_enrolled_images(request: DeleteEnrolledImagesRequest):
    """
    Deletes one or more enrolled images for a specific person and updates the encodings file.
    """
    person_name = request.person_name
    filenames = request.filenames or []
    if not filenames:
        return {"status": "no-op", "message": "No filenames provided.", "deleted_files": 0, "removed_encodings": 0}

    # Reuse the same name sanitization rule as enrollment/listing.
    sanitized_name = "".join(c for c in person_name if c.isalnum() or c in (' ', '_', '-')).rstrip()
    target_dir = os.path.join(ENROLLMENT_FOLDER, sanitized_name)

    # Prevent path traversal.
    if not os.path.abspath(target_dir).startswith(os.path.abspath(ENROLLMENT_FOLDER)):
        raise HTTPException(status_code=403, detail="Access to this folder is forbidden.")

    if not os.path.isdir(target_dir):
        raise HTTPException(status_code=404, detail=f"Directory for '{person_name}' not found.")

    deleted_paths: List[str] = []
    for name in filenames:
        safe_name = os.path.basename(name)
        image_path = os.path.join(target_dir, safe_name)
        try:
            if os.path.isfile(image_path):
                os.remove(image_path)
                deleted_paths.append(os.path.abspath(image_path))
        except Exception as e:
            print(f"Error deleting enrolled image '{image_path}': {e}")

    removed_encodings = 0
    # Update encodings file to remove references to deleted images.
    if deleted_paths and os.path.exists(ENCODINGS_FILE):
        try:
            with open(ENCODINGS_FILE, "rb") as f:
                data = pickle.load(f)

            encodings = data.get("encodings", [])
            names = data.get("names", [])
            paths = data.get("paths", [])

            if paths:
                keep_indices = [i for i, p in enumerate(paths) if os.path.abspath(p) not in deleted_paths]
                removed_encodings = len(paths) - len(keep_indices)

                encodings = [encodings[i] for i in keep_indices]
                names = [names[i] for i in keep_indices]
                paths = [paths[i] for i in keep_indices]

                with open(ENCODINGS_FILE, "wb") as f:
                    pickle.dump(
                        {
                            "encodings": encodings,
                            "names": names,
                            "paths": paths,
                        },
                        f,
                    )
        except Exception as e:
            print(f"Error updating encodings file during enrolled image deletion: {e}")

    return {
        "status": "success",
        "message": f"Deleted {len(deleted_paths)} image(s) for '{person_name}'.",
        "deleted_files": len(deleted_paths),
        "removed_encodings": removed_encodings,
    }

# NEW: Endpoint to gracefully shut down the server
@app.post("/api/shutdown")
async def shutdown_server():
    """
    A dedicated endpoint to gracefully shut down the Uvicorn server.
    This is called by the Tauri frontend just before exiting.
    """
    print("Shutdown signal received. Server is terminating.")
    # A small delay can help ensure the HTTP response is sent before shutdown.
    await asyncio.sleep(0.1) 
    
    # This is a common way to stop the server from within an endpoint.
    # It might cause a clean exit or raise an exception that the runner handles.
    os.kill(os.getpid(), signal.SIGTERM)
    return {"status": "shutting down"}


# --- Static File Serving ---
# This should point to the build output of your frontend
# ==============================================================================
#  Main Execution Block
# ==============================================================================
BOOKS_FILE = APP_DATA_DIR / "memory_books.json"
VIDEOS_DIR = APP_DATA_DIR / "Videos"
VIDEOS_DIR.mkdir(parents=True, exist_ok=True)
AUDIO_DIR = APP_DATA_DIR / "EditorAudio"
AUDIO_DIR.mkdir(parents=True, exist_ok=True)

def _load_editor_audio_assets():
    try:
        return json.loads((APP_DATA_DIR / "editor_audio.json").read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return []

@app.post("/api/editor/audio")
async def memoir_editor_audio_upload(file: UploadFile = File(...)):
    content = await file.read()
    if not content:
        raise HTTPException(status_code=400, detail="音频文件为空")
    if len(content) > 100 * 1024 * 1024:
        raise HTTPException(status_code=413, detail="音频文件超过 100MB")
    rows = _load_editor_audio_assets()
    asset_id = max([int(row.get("id", 0)) for row in rows] + [0]) + 1
    suffix = Path(file.filename or "audio.m4a").suffix or ".m4a"
    stored = f"{uuid.uuid4().hex}{suffix}"
    (AUDIO_DIR / stored).write_bytes(content)
    row = {"id": asset_id, "filename": file.filename or stored, "stored": stored,
           "url": f"/api/editor/audio/{asset_id}/file", "duration": _video_duration_seconds(AUDIO_DIR / stored)}
    rows.append(row)
    (APP_DATA_DIR / "editor_audio.json").write_text(json.dumps(rows, ensure_ascii=False), encoding="utf-8")
    return row

@app.post("/api/editor/audio/extract")
async def memoir_editor_audio_extract(payload: dict = Body(...)):
    rows = await memoir_videos_list()
    try:
        video_id = int(payload.get("video_id"))
        start = max(0.0, float(payload.get("start", 0)))
        end = float(payload.get("end", 0))
    except (TypeError, ValueError):
        raise HTTPException(status_code=400, detail="视频或音频提取范围无效")
    item = next((row for row in rows if int(row.get("id", 0)) == video_id), None)
    if not item:
        raise HTTPException(status_code=404, detail="视频素材不存在")
    source = VIDEOS_DIR / Path(item["stored"]).name
    if not source.is_file():
        raise HTTPException(status_code=404, detail="视频文件缺失")
    duration = _video_duration_seconds(source)
    end = min(end, duration) if duration > 0 else end
    if end <= start:
        raise HTTPException(status_code=400, detail="提取结束位置必须晚于开始位置")
    binary = _ffmpeg_executable()
    if not binary:
        raise HTTPException(status_code=503, detail="后端需安装 ffmpeg 才能提取音频")
    stored = f"{uuid.uuid4().hex}.m4a"
    target = AUDIO_DIR / stored
    try:
        with tempfile.TemporaryDirectory(prefix="memoir-audio-") as work:
            encoded = Path(work) / stored
            proc = await asyncio.create_subprocess_exec(
                binary, "-y", "-ss", str(start), "-i", str(source), "-t", str(end - start),
                "-vn", "-c:a", "aac", "-b:a", "192k", "-movflags", "+faststart", str(encoded),
                stdout=asyncio.subprocess.DEVNULL, stderr=asyncio.subprocess.PIPE,
            )
            _, err = await asyncio.wait_for(proc.communicate(), timeout=300)
            if proc.returncode != 0 or not encoded.is_file() or not encoded.stat().st_size:
                raise HTTPException(status_code=422, detail=f"提取音频失败：{err.decode(errors='replace')[-400:]}")
            await asyncio.to_thread(shutil.copy2, encoded, target)
    except asyncio.TimeoutError as exc:
        target.unlink(missing_ok=True)
        raise HTTPException(status_code=504, detail="提取音频超时") from exc
    audio_rows = _load_editor_audio_assets()
    asset_id = max([int(row.get("id", 0)) for row in audio_rows] + [0]) + 1
    audio_row = {"id": asset_id, "filename": f"提取音频_{item.get('filename', '视频')}",
                 "stored": stored, "url": f"/api/editor/audio/{asset_id}/file", "duration": end - start}
    audio_rows.append(audio_row)
    (APP_DATA_DIR / "editor_audio.json").write_text(json.dumps(audio_rows, ensure_ascii=False), encoding="utf-8")
    return audio_row

@app.get("/api/editor/audio/{asset_id}/file")
async def memoir_editor_audio_file(asset_id: int):
    item = next((row for row in _load_editor_audio_assets() if int(row.get("id", 0)) == asset_id), None)
    if not item:
        raise HTTPException(status_code=404, detail="音频素材不存在")
    path = AUDIO_DIR / Path(item["stored"]).name
    if not path.is_file():
        raise HTTPException(status_code=404, detail="音频文件缺失")
    import mimetypes
    return FileResponse(path, media_type=mimetypes.guess_type(path.name)[0] or "audio/mpeg")

def _ffmpeg_executable():
    binary=shutil.which("ffmpeg")
    if binary: return binary
    try:
        import imageio_ffmpeg
        return imageio_ffmpeg.get_ffmpeg_exe()
    except Exception: return None

def _video_duration_seconds(path: Path) -> float:
    binary=_ffmpeg_executable()
    if not binary:return 0.0
    try:
        result=subprocess.run([binary,"-i",str(path)],capture_output=True,text=True,timeout=30)
        match=re.search(r"Duration: (\d+):(\d+):(\d+(?:\.\d+)?)",result.stderr or "")
        if match:return int(match.group(1))*3600+int(match.group(2))*60+float(match.group(3))
    except (subprocess.SubprocessError,OSError):pass
    return 0.0

def _books_read():
    try: return json.loads(BOOKS_FILE.read_text(encoding="utf-8"))
    except (OSError, ValueError): return []

def _books_write(rows):
    tmp = BOOKS_FILE.with_suffix(".tmp")
    tmp.write_text(json.dumps(rows, ensure_ascii=False), encoding="utf-8")
    tmp.replace(BOOKS_FILE)

@app.get("/api/memory-books")
async def memoir_books_list(): return _books_read()

@app.post("/api/memory-books")
async def memoir_books_create(payload: dict = Body(...)):
    rows = _books_read(); now = datetime.utcnow().isoformat()
    row = {**payload, "id": max([int(x.get("id", 0)) for x in rows] + [0]) + 1, "created_at": now, "updated_at": now}
    rows.insert(0, row); _books_write(rows); return row

@app.put("/api/memory-books/{book_id}")
async def memoir_books_update(book_id: int, payload: dict = Body(...)):
    rows = _books_read()
    for i, row in enumerate(rows):
        if int(row.get("id", 0)) == book_id:
            rows[i] = {**row, **payload, "id": book_id, "updated_at": datetime.utcnow().isoformat()}; _books_write(rows); return rows[i]
    raise HTTPException(status_code=404, detail="Memory book not found")

@app.delete("/api/memory-books/{book_id}")
async def memoir_books_delete(book_id: int):
    rows = _books_read(); kept = [r for r in rows if int(r.get("id", 0)) != book_id]
    if len(kept) == len(rows): raise HTTPException(status_code=404, detail="Memory book not found")
    _books_write(kept); return {"status": "ok"}

@app.post("/api/ai/book-captions")
async def memoir_book_captions(payload: dict = Body(...)):
    key = os.environ.get("DEEPSEEK_API_KEY", "").strip()
    if not key:
        raise HTTPException(status_code=503, detail="请在后端环境设置 DEEPSEEK_API_KEY")
    try:
        ids = list(dict.fromkeys(int(value) for value in (payload.get("photo_ids") or []) if int(value) > 0))
    except (TypeError, ValueError):
        raise HTTPException(status_code=422, detail="photo_ids 必须是照片 ID 列表")
    if not ids:
        return {"captions": []}
    voice = str(payload.get("voice", "纪实白描"))
    title = str(payload.get("title", ""))
    context = str(payload.get("context", ""))
    profile = _get_personality_profile(str(payload.get("personality") or "gentle"))
    try:
        docs = await asyncio.to_thread(get_enhanced_docs, ids)
        facts: List[str] = []
        for pid in ids:
            doc = docs.get(str(pid), {}) if isinstance(docs, dict) else {}
            facts.append(await _ensure_photo_description(pid, doc, key))

        messages = [
            {
                "role": "system",
                "content": (
                    "你为家庭回忆书写简短、自然、有画面感的中文照片配文。"
                    f"当前助手性格「{profile['label']}」：{profile['caption']}"
                    "严格根据每张照片的视觉描述写作，不编造人物身份、地点或未提供的事件。禁止输出星号或Markdown符号。"
                    "必须输出 JSON 对象，格式为 {\"captions\":[\"配文1\",\"配文2\"]}；"
                    "数组长度必须与照片数量一致，每条不超过40个汉字。"
                ),
            },
            {
                "role": "user",
                "content": (
                    f"书名：{title}；补充背景：{context}；写作语气：{voice}。"
                    f"照片视觉描述（按顺序）：{json.dumps(facts, ensure_ascii=False)}。"
                    "请为每张照片分别写一句适合作为回忆书页配文的短句，并输出 JSON。"
                ),
            },
        ]
        raw = await asyncio.to_thread(
            _call_deepseek_chat,
            messages,
            key,
            {"type": "json_object"},
        )
        parsed = json.loads(raw)
        values = parsed.get("captions") if isinstance(parsed, dict) else None
        if not isinstance(values, list):
            raise HTTPException(status_code=502, detail="AI 返回的配文格式不正确，请重试。")
        captions = [_clean_ai_plain_text(str(value).strip()) for value in values[:len(ids)]]
        if len(captions) != len(ids) or any(not caption for caption in captions):
            raise HTTPException(status_code=502, detail="AI 没有为所有照片生成配文，请重试。")
        return {"captions": captions}
    except HTTPException:
        raise
    except Exception as exc:
        logger.exception("DeepSeek book-caption generation failed")
        raise HTTPException(status_code=502, detail=f"DeepSeek 配文失败：{exc}") from exc

def _load_videos_manifest() -> List[Dict[str, Any]]:
    try:
        data = json.loads((APP_DATA_DIR / "videos.json").read_text(encoding="utf-8"))
        if isinstance(data, list):
            return [row for row in data if isinstance(row, dict)]
    except (OSError, ValueError):
        pass
    return []


def _save_videos_manifest(rows: List[Dict[str, Any]]) -> None:
    videos_file = APP_DATA_DIR / "videos.json"
    temp_file = videos_file.with_suffix(".json.tmp")
    temp_file.write_text(json.dumps(rows, ensure_ascii=False), encoding="utf-8")
    temp_file.replace(videos_file)


@app.get("/api/videos")
async def memoir_videos_list():
    return [row for row in _load_videos_manifest() if not row.get("hidden")]

@app.delete("/api/videos/{video_id}")
async def memoir_video_delete(video_id: int):
    rows = _load_videos_manifest()
    item = next((row for row in rows if int(row.get("id", 0)) == video_id), None)
    if not item:
        raise HTTPException(status_code=404, detail="视频素材不存在")
    source = VIDEOS_DIR / Path(str(item.get("stored", ""))).name
    if source.is_file():
        try:
            await asyncio.to_thread(source.unlink)
        except OSError as exc:
            raise HTTPException(status_code=500, detail=f"视频文件删除失败：{exc}") from exc
    kept = [row for row in rows if int(row.get("id", 0)) != video_id]
    _save_videos_manifest(kept)
    return {"status": "ok", "deleted_id": video_id, "filename": item.get("filename", "")}

@app.get("/api/videos/{video_id}/frames")
async def memoir_video_frames(video_id:int,count:int=Query(9,ge=2,le=20)):
    rows=_load_videos_manifest(); item=next((x for x in rows if int(x["id"])==video_id),None)
    if not item: raise HTTPException(status_code=404,detail="Video not found")
    src=VIDEOS_DIR/Path(item["stored"]).name; shots=[]
    duration=max(float(item.get("duration",10)),0.1)
    for i in range(count):
        t=float(i+1)/(count+1)*duration
        name=f"{uuid.uuid4().hex}.jpg"; dst=APP_DATA_DIR/name
        try:
            binary=_ffmpeg_executable()
            if not binary: raise FileNotFoundError("ffmpeg")
            with tempfile.TemporaryDirectory(prefix="memoir-frame-") as work:
                encoded=Path(work)/name
                p=await asyncio.create_subprocess_exec(binary,"-y","-ss",str(t),"-i",str(src),"-frames:v","1","-vf","scale=320:-1",str(encoded),stdout=asyncio.subprocess.DEVNULL,stderr=asyncio.subprocess.PIPE)
                _,err=await asyncio.wait_for(p.communicate(),timeout=60)
                if p.returncode==0 and encoded.is_file() and encoded.stat().st_size:
                    await asyncio.to_thread(shutil.copy2,encoded,dst)
        except FileNotFoundError as exc:
            raise HTTPException(status_code=503,detail="请在后端安装 ffmpeg 以截取视频封面") from exc
        if dst.exists():
            import base64
            shots.append({"index":i,"time":t,"thumbnail":"data:image/jpeg;base64,"+base64.b64encode(dst.read_bytes()).decode()});dst.unlink(missing_ok=True)
    if not shots: raise HTTPException(status_code=503,detail="请在后端安装 ffmpeg 以截取封面")
    return shots

@app.post("/api/videos/{video_id}/ai-rename")
async def memoir_video_ai_rename(video_id: int):
    api_key = os.environ.get("DEEPSEEK_API_KEY", "").strip()
    if not api_key:
        raise HTTPException(status_code=503, detail="请在后端环境设置 DEEPSEEK_API_KEY")
    rows = _load_videos_manifest()
    item = next((row for row in rows if int(row.get("id", 0)) == video_id), None)
    if not item:
        raise HTTPException(status_code=404, detail="视频素材不存在")
    source = VIDEOS_DIR / Path(item["stored"]).name
    if not source.is_file():
        raise HTTPException(status_code=404, detail="视频文件缺失")
    binary = _ffmpeg_executable()
    if not binary:
        raise HTTPException(status_code=503, detail="后端需安装 ffmpeg 才能读取视频画面")

    duration = float(item.get("duration") or 0) or _video_duration_seconds(source) or 5.0
    sample_ratios = (0.08, 0.28, 0.5, 0.72, 0.92)
    frame_paths = []
    try:
        with tempfile.TemporaryDirectory(prefix="memoir-video-name-") as work:
            work_path = Path(work)
            for index, ratio in enumerate(sample_ratios):
                timestamp = min(duration * ratio, max(0.0, duration - 0.05))
                frame = work_path / f"frame-{index}.jpg"
                process = await asyncio.create_subprocess_exec(
                    binary, "-y", "-ss", str(timestamp), "-i", str(source),
                    "-frames:v", "1", "-vf", "scale=360:202:force_original_aspect_ratio=decrease,pad=360:202:(ow-iw)/2:(oh-ih)/2",
                    "-q:v", "4", str(frame), stdout=asyncio.subprocess.DEVNULL,
                    stderr=asyncio.subprocess.PIPE,
                )
                await asyncio.wait_for(process.communicate(), timeout=60)
                if process.returncode == 0 and frame.is_file() and frame.stat().st_size:
                    frame_paths.append((timestamp, frame))
            if not frame_paths:
                raise HTTPException(status_code=422, detail="无法从视频中提取画面")

            try:
                from PIL import Image, ImageDraw
                from io import BytesIO
            except ImportError as exc:
                raise HTTPException(status_code=503, detail="后端缺少 Pillow，无法分析视频画面") from exc

            columns = 3
            tile_width, tile_height, label_height = 360, 202, 30
            rows_count = (len(frame_paths) + columns - 1) // columns
            sheet = Image.new("RGB", (columns * tile_width, rows_count * (tile_height + label_height)), "white")
            draw = ImageDraw.Draw(sheet)
            for index, (timestamp, frame_path) in enumerate(frame_paths):
                with Image.open(frame_path) as opened:
                    frame_image = opened.convert("RGB")
                x = (index % columns) * tile_width
                y = (index // columns) * (tile_height + label_height)
                sheet.paste(frame_image, (x, y))
                draw.text((x + 8, y + tile_height + 7), f"画面 {index + 1} · {timestamp:.1f}s", fill="#26364d")
            encoded_sheet = BytesIO()
            sheet.save(encoded_sheet, format="JPEG", quality=88, optimize=True)
            image_data_url = "data:image/jpeg;base64," + base64.b64encode(encoded_sheet.getvalue()).decode("ascii")
            generated = await asyncio.to_thread(
                _call_deepseek_vision,
                image_data_url,
                api_key,
                "请根据这张视频关键帧拼图概括视频主要内容，生成一个简洁、准确、适合做文件名的中文名称。只返回名称，控制在 4 到 16 个汉字，不要引号、解释、序号或文件扩展名；不要猜测画面里看不清的信息。",
                "你是视频素材命名助手。只根据图中关键帧概括视频的主要场景或活动，输出简洁准确的中文名称。只输出名称，不写句子、解释、标点或扩展名；看不清时用中性名称，不猜测人物身份。",
            )
    except asyncio.TimeoutError as exc:
        raise HTTPException(status_code=504, detail="读取视频画面超时") from exc

    previous_name = str(item.get("filename") or "视频")
    suffix = Path(previous_name).suffix or Path(source.name).suffix or ".mp4"
    cleaned = generated.strip().splitlines()[0] if generated.strip() else ""
    cleaned = re.sub(r"^(视频名称|建议名称|名称)\s*[:：]\s*", "", cleaned)
    cleaned = cleaned.strip(" \t\r\n\"'`“”‘’《》。！？!?,，；;:：")
    cleaned = re.sub(r"[<>:/\\|?*\x00-\x1f]", "", cleaned)
    cleaned = re.sub(r"\s+", "", cleaned)
    for known_suffix in (".mp4", ".mov", ".m4v", ".webm", ".avi", ".mkv"):
        if cleaned.lower().endswith(known_suffix):
            cleaned = cleaned[:-len(known_suffix)]
            break
    cleaned = cleaned[:32].rstrip(" ._-，。")
    if not cleaned:
        raise HTTPException(status_code=502, detail="AI 没有生成有效的视频名称")
    item["filename"] = f"{cleaned}{suffix}"
    _save_videos_manifest(rows)
    return {"id": video_id, "previous_filename": previous_name, "filename": item["filename"]}

@app.post("/api/videos/{video_id}/cover")
async def memoir_video_cover(video_id:int,payload:dict=Body(...)):
    rows=_load_videos_manifest();item=next((x for x in rows if int(x["id"])==video_id),None)
    if not item: raise HTTPException(status_code=404,detail="Video not found")
    name=f"{uuid.uuid4().hex}.jpg";dst=APP_DATA_DIR/name;src=VIDEOS_DIR/Path(item["stored"]).name
    try:
        binary=_ffmpeg_executable()
        if not binary: raise FileNotFoundError("ffmpeg")
        with tempfile.TemporaryDirectory(prefix="memoir-cover-") as work:
            encoded=Path(work)/name
            p=await asyncio.create_subprocess_exec(binary,"-y","-ss",str(float(payload.get("time",0))),"-i",str(src),"-frames:v","1",str(encoded),stdout=asyncio.subprocess.DEVNULL,stderr=asyncio.subprocess.PIPE)
            _,err=await asyncio.wait_for(p.communicate(),timeout=60)
            if p.returncode==0 and encoded.is_file() and encoded.stat().st_size:
                await asyncio.to_thread(shutil.copy2,encoded,dst)
    except FileNotFoundError as exc:
        raise HTTPException(status_code=503,detail="请在后端安装 ffmpeg 以提取视频封面") from exc
    if not dst.exists():raise HTTPException(status_code=503,detail="无法提取封面，请检查后端 ffmpeg")
    return {"url":f"/api/covers/{name}"}

@app.get("/api/covers/{name}")
async def memoir_cover_file(name:str):
    path=APP_DATA_DIR/Path(name).name
    if not path.is_file():raise HTTPException(status_code=404,detail="Cover missing")
    return FileResponse(path,media_type="image/jpeg")

@app.post("/api/videos/batch")
async def memoir_videos_upload(files: List[UploadFile] = File(...)):
    rows = _load_videos_manifest(); added = []
    for f in files:
        data = await f.read()
        if not data: continue
        if len(data) > 200 * 1024 * 1024:
            raise HTTPException(status_code=413, detail=f"视频 {f.filename or ''} 超过 200MB 限制")
        vid = max([int(x.get("id", 0)) for x in rows] + [0]) + 1
        name = f"{uuid.uuid4().hex}{Path(f.filename or 'clip.mp4').suffix or '.mp4'}"
        target = VIDEOS_DIR / name
        target.write_bytes(data)
        duration = 0.0
        duration = _video_duration_seconds(target)
        item = {"id": vid, "filename": f.filename or name, "stored": name, "url": f"/api/videos/{vid}/file", "duration": duration, "width": 0, "height": 0}
        rows.append(item); added.append(item)
    _save_videos_manifest(rows)
    return {"added": added, "duplicates": []}

@app.post("/api/videos/from-photos")
async def memoir_videos_from_photos(payload: dict = Body(...)):
    photo_ids = list(dict.fromkeys(int(x) for x in payload.get("photo_ids", []) if str(x).isdigit()))
    if not photo_ids: raise HTTPException(status_code=400, detail="请至少选择一张图库照片")
    duration = min(max(float(payload.get("duration", 3.0)), 1.0), 15.0)
    use_motion = bool(payload.get("motion", False))
    hidden = bool(payload.get("hidden", False))
    binary = _ffmpeg_executable()
    if not binary: raise HTTPException(status_code=503, detail="需要 ffmpeg 才能把照片加入视频剪辑")
    rows = _load_videos_manifest(); added = []
    for photo_id in photo_ids:
        doc = await asyncio.to_thread(_resolve_photo_doc, photo_id)
        if not doc or not doc.get("relative_path"):
            raise HTTPException(status_code=404, detail=f"图库照片 {photo_id} 不存在")
        image_path = _build_photo_path(str(doc["relative_path"]))
        if not image_path.is_file(): raise HTTPException(status_code=404, detail=f"图库照片 {photo_id} 文件不存在")
        name=f"{uuid.uuid4().hex}.mp4"; target=VIDEOS_DIR/name
        # Sandboxed app builds may let the backend write app data while denying
        # the ffmpeg child process direct access to that directory. Encode in a
        # temporary directory, then let the backend persist the finished file.
        with tempfile.TemporaryDirectory(prefix="memoir-photo-video-") as work_dir:
            encoded = Path(work_dir) / name
            if use_motion:
                frames = max(30, int(round(duration * 30)))
                process = await asyncio.create_subprocess_exec(
                    binary, "-y", "-i", str(image_path),
                    "-vf",
                    f"scale=1440:2560:force_original_aspect_ratio=decrease,pad=1440:2560:(ow-iw)/2:(oh-ih)/2,zoompan=z='min(zoom+0.001,1.08)':d={frames}:x='iw/2-(iw/zoom/2)':y='ih/2-(ih/zoom/2)':s=720x1280:fps=30,format=yuv420p",
                    "-an", "-c:v", "libx264", "-preset", "veryfast", "-pix_fmt", "yuv420p",
                    "-movflags", "+faststart", "-f", "mp4", str(encoded),
                    stdout=asyncio.subprocess.DEVNULL, stderr=asyncio.subprocess.PIPE,
                )
                _, err = await process.communicate()
                if process.returncode != 0 or not encoded.is_file() or encoded.stat().st_size == 0:
                    use_motion = False
            if not use_motion:
                process=await asyncio.create_subprocess_exec(
                    binary,"-y","-loop","1","-framerate","30","-i",str(image_path),
                    "-t",str(duration),"-vf",
                    "scale=720:1280:force_original_aspect_ratio=decrease,pad=720:1280:(ow-iw)/2:(oh-ih)/2,fps=30,format=yuv420p",
                    "-an","-c:v","libx264","-preset","veryfast","-pix_fmt","yuv420p",
                    "-r","30","-movflags","+faststart","-f","mp4",str(encoded),
                    stdout=asyncio.subprocess.DEVNULL,stderr=asyncio.subprocess.PIPE)
                _,err=await process.communicate()
            if process.returncode != 0 or not encoded.is_file() or encoded.stat().st_size == 0:
                raise HTTPException(status_code=500,detail=f"照片转视频失败：{err.decode(errors='replace')[-300:]}")
            try:
                await asyncio.to_thread(shutil.copy2, encoded, target)
            except OSError as exc:
                target.unlink(missing_ok=True)
                raise HTTPException(status_code=500,detail=f"后端无法保存成片到图库目录：{exc}") from exc
        video_id=max([int(x.get("id",0)) for x in rows]+[0])+1
        item={"id":video_id,"filename":f"照片剪辑_{doc.get('filename') or photo_id}.mp4","stored":name,"url":f"/api/videos/{video_id}/file","duration":duration,"width":0,"height":0,"source_photo_id":photo_id}
        if hidden:
            item["hidden"] = True
        rows.append(item); added.append(item)
    _save_videos_manifest(rows)
    return {"added":added}


async def _memoir_apply_photo_effects(photo_ids: List[int], effect: str) -> List[dict]:
    """Create effect copies in the shared gallery; originals are never overwritten."""
    from io import BytesIO
    from PIL import Image, ImageEnhance, ImageFilter, ImageOps
    try:
        from pillow_heif import register_heif_opener
        register_heif_opener()
    except ImportError:
        pass

    results = []
    for photo_id in photo_ids:
        doc = await asyncio.to_thread(get_image_from_mongo, photo_id)
        if not doc or not doc.get("relative_path"):
            raise HTTPException(status_code=404, detail=f"图库照片 {photo_id} 不存在")
        source = _build_photo_path(str(doc["relative_path"]))
        if not source.is_file():
            raise HTTPException(status_code=404, detail=f"图库照片 {photo_id} 文件不存在")
        try:
            with Image.open(source) as opened:
                image = ImageOps.exif_transpose(opened).convert("RGB")
            if effect == "black_white":
                image = ImageOps.grayscale(image).convert("RGB")
            elif effect == "retro":
                image = ImageOps.colorize(ImageOps.grayscale(image), "#30251d", "#f5d9a6")
                image = ImageEnhance.Contrast(image).enhance(1.08)
            elif effect == "bright":
                image = ImageEnhance.Brightness(image).enhance(1.22)
                image = ImageEnhance.Contrast(image).enhance(1.04)
            elif effect == "warm":
                tint = Image.new("RGB", image.size, "#ffc477")
                image = Image.blend(image, tint, 0.13)
            elif effect == "cool":
                tint = Image.new("RGB", image.size, "#86bfff")
                image = Image.blend(image, tint, 0.11)
            elif effect == "sharpen":
                image = image.filter(ImageFilter.UnsharpMask(radius=2, percent=145, threshold=3))
            else:
                raise HTTPException(status_code=400, detail="暂不支持这个照片效果")
            output = BytesIO()
            image.save(output, format="JPEG", quality=92, optimize=True)
        except HTTPException:
            raise
        except Exception as exc:
            raise HTTPException(status_code=422, detail=f"照片 {photo_id} 无法处理：{exc}") from exc

        filename = f"拾光_{effect}_{Path(str(doc.get('filename') or photo_id)).stem}.jpg"
        relative_path, stored_filename, filesize = _save_photo_file_from_bytes(output.getvalue(), filename)
        now = datetime.utcnow()
        new_id = await asyncio.to_thread(allocate_photo_id)
        await asyncio.to_thread(
            upsert_image_base,
            img_id=int(new_id),
            filename=stored_filename,
            relative_path=relative_path,
            mime_type="image/jpeg",
            filesize=filesize,
            created_at=now,
            updated_at=now,
        )
        results.append({"id": int(new_id), "url": f"/api/photos/{int(new_id)}/file"})
    return results

@app.get("/api/videos/{video_id}/file")
async def memoir_video_file(video_id: int):
    rows = _load_videos_manifest(); item = next((x for x in rows if int(x["id"]) == video_id), None)
    if not item: raise HTTPException(status_code=404, detail="Video not found")
    path = VIDEOS_DIR / Path(item["stored"]).name
    if not path.is_file(): raise HTTPException(status_code=404, detail="Video file missing")
    import mimetypes
    ext_mime = {
        ".mp4": "video/mp4",
        ".m4v": "video/mp4",
        ".mov": "video/quicktime",
        ".webm": "video/webm",
        ".avi": "video/x-msvideo",
        ".mkv": "video/x-matroska",
    }.get(path.suffix.lower())
    media_type = ext_mime or mimetypes.guess_type(path.name)[0] or "video/mp4"
    return FileResponse(path, media_type=media_type)

@app.post("/api/videos/{video_id}/trim")
async def memoir_video_trim(video_id: int, payload: dict = Body(...)):
    rows = _load_videos_manifest(); item = next((x for x in rows if int(x["id"]) == video_id), None)
    if not item: raise HTTPException(status_code=404, detail="Video not found")
    start=max(0.0,float(payload.get("start",0))); end=float(payload.get("end",0))
    if end<=start: raise HTTPException(status_code=400,detail="结束时间必须大于开始时间")
    source=VIDEOS_DIR/Path(item["stored"]).name; name=f"{uuid.uuid4().hex}.mp4"; target=VIDEOS_DIR/name
    try:
        binary=_ffmpeg_executable()
        if not binary: raise FileNotFoundError("ffmpeg")
        with tempfile.TemporaryDirectory(prefix="memoir-trim-") as work:
            encoded=Path(work)/name
            proc=await asyncio.create_subprocess_exec(binary,"-y","-ss",str(start),"-i",str(source),"-t",str(end-start),"-c:v","libx264","-c:a","aac",str(encoded),stdout=asyncio.subprocess.DEVNULL,stderr=asyncio.subprocess.PIPE)
            _,err=await asyncio.wait_for(proc.communicate(),timeout=900)
            if proc.returncode==0 and encoded.is_file() and encoded.stat().st_size:
                await asyncio.to_thread(shutil.copy2,encoded,target)
    except (FileNotFoundError,asyncio.TimeoutError) as exc:
        target.unlink(missing_ok=True); raise HTTPException(status_code=503,detail="后端需安装 ffmpeg 才能导出剪辑") from exc
    if proc.returncode!=0 or not target.is_file() or target.stat().st_size==0:
        target.unlink(missing_ok=True); raise HTTPException(status_code=500,detail=(err or b"ffmpeg error").decode(errors="replace")[-500:])
    new_id=max([int(x.get("id",0)) for x in rows]+[0])+1
    result={"id":new_id,"filename":f"剪辑_{item['filename']}","stored":name,"url":f"/api/videos/{new_id}/file","duration":end-start,"width":0,"height":0}
    rows.append(result); _save_videos_manifest(rows); return result

@app.post("/api/videos/render-project")
async def memoir_video_render_project(payload: dict = Body(...)):
    rows = _load_videos_manifest()
    clips = payload.get("clips") or []
    if not clips:
        raise HTTPException(status_code=400, detail="时间轴为空，无法导出")
    if len(clips) > 30:
        raise HTTPException(status_code=400, detail="单个项目最多导出 30 段素材")
    binary = _ffmpeg_executable()
    if not binary:
        raise HTTPException(status_code=503, detail="缺少 ffmpeg，无法导出剪辑")

    quality = str(payload.get("quality", "1080p")).lower().replace(" ", "")
    canvas = {"480p": (480, 854), "720p": (720, 1280), "1080p": (1080, 1920),
              "2k": (1440, 2560), "4k": (2160, 3840)}
    width, height = canvas.get(quality, canvas["1080p"])
    project_id = uuid.uuid4().hex
    output = VIDEOS_DIR / f"{project_id}.mp4"
    total_duration = 0.0
    global_mute = bool(payload.get("mute_original", False))
    effects = {
        "black_white": "hue=s=0",
        "warm": "colorbalance=rs=0.08:bs=-0.08",
        "cool": "colorbalance=rs=-0.08:bs=0.08",
        "retro": "hue=s=0.75,eq=contrast=1.12:brightness=0.025",
        "bright": "eq=brightness=0.08",
    }
    try:
        with tempfile.TemporaryDirectory(prefix="memoir-edit-") as work:
            work_path = Path(work)
            parts = []
            normalized_clips = []
            for index, clip in enumerate(clips):
                try:
                    video_id = int(clip.get("video_id"))
                    start = max(0.0, float(clip.get("start", 0)))
                    end = float(clip.get("end", 0))
                except (TypeError, ValueError):
                    raise HTTPException(status_code=400, detail="时间轴片段参数无效")
                item = next((row for row in rows if int(row.get("id", 0)) == video_id), None)
                if not item or end <= start:
                    raise HTTPException(status_code=400, detail="时间轴包含无效素材或时间范围")
                source = VIDEOS_DIR / Path(item["stored"]).name
                if not source.is_file():
                    raise HTTPException(status_code=404, detail=f"素材文件缺失：{item.get('filename', '')}")
                duration = end - start
                total_duration += duration
                normalized_clips.append({**clip, "start": start, "end": end, "duration": duration})
                part = work_path / f"part-{index:03d}.mp4"
                probe = await asyncio.to_thread(
                    subprocess.run, [binary, "-i", str(source)], capture_output=True, text=True, timeout=30
                )
                has_audio = "Audio:" in (probe.stderr or "") and not global_mute and not bool(clip.get("mute", False))
                args = [binary, "-y", "-ss", str(start), "-i", str(source)]
                if has_audio:
                    args += ["-t", str(duration), "-map", "0:v:0", "-map", "0:a:0", "-af", "apad"]
                else:
                    args += ["-f", "lavfi", "-t", str(duration), "-i",
                             "anullsrc=channel_layout=stereo:sample_rate=44100", "-t", str(duration),
                             "-map", "0:v:0", "-map", "1:a:0"]
                effect = effects.get(str(clip.get("effect", "original")), "")
                filters = [f"scale={width}:{height}:force_original_aspect_ratio=decrease",
                           f"pad={width}:{height}:(ow-iw)/2:(oh-ih)/2", "fps=30", "format=yuv420p"]
                if effect:
                    filters.insert(0, effect)
                args += ["-vf", ",".join(filters), "-c:v", "libx264", "-preset", "veryfast", "-crf", "23",
                         "-c:a", "aac", "-ar", "44100", "-ac", "2", "-movflags", "+faststart", str(part)]
                proc = await asyncio.create_subprocess_exec(
                    *args, stdout=asyncio.subprocess.DEVNULL, stderr=asyncio.subprocess.PIPE
                )
                _, err = await asyncio.wait_for(proc.communicate(), timeout=900)
                if proc.returncode != 0:
                    raise HTTPException(status_code=500, detail=f"片段 {index + 1} 处理失败：{err.decode(errors='replace')[-300:]}")
                parts.append(part)

            manifest = work_path / "concat.txt"
            manifest.write_text(
                "".join(f"file '{str(part).replace(chr(39), chr(39) + chr(92) + chr(39) + chr(39))}'\n" for part in parts),
                encoding="utf-8",
            )
            master = work_path / "master.mp4"
            proc = await asyncio.create_subprocess_exec(
                binary, "-y", "-f", "concat", "-safe", "0", "-i", str(manifest), "-c", "copy",
                "-movflags", "+faststart", str(master), stdout=asyncio.subprocess.DEVNULL,
                stderr=asyncio.subprocess.PIPE,
            )
            _, err = await asyncio.wait_for(proc.communicate(), timeout=900)
            if proc.returncode != 0:
                raise HTTPException(status_code=500, detail=f"合并成片失败：{err.decode(errors='replace')[-300:]}")

            ffmpeg_args = [binary, "-y", "-i", str(master)]
            filter_graph = ["[0:v]null[v0]"]
            current_video = "v0"
            input_index = 1
            for pip_index, pip in enumerate(payload.get("pip", [])[:3]):
                pip_id = int(pip.get("video_id", 0))
                pip_item = next((row for row in rows if int(row.get("id", 0)) == pip_id), None)
                if not pip_item:
                    continue
                pip_source = VIDEOS_DIR / Path(pip_item["stored"]).name
                if not pip_source.is_file():
                    continue
                pip_start = max(0.0, float(pip.get("start", 0)))
                pip_end = min(total_duration, float(pip.get("end", total_duration)))
                if pip_end <= pip_start:
                    continue
                pip_scale = min(max(float(pip.get("scale", 0.32)), 0.18), 0.55)
                pip_width = max(2, int(width * pip_scale) // 2 * 2)
                ffmpeg_args += ["-i", str(pip_source)]
                pip_label = f"pip{pip_index}"
                out_label = f"v{pip_index + 1}"
                px = min(max(float(pip.get("x", 0.68)), 0), 1)
                py = min(max(float(pip.get("y", 0.67)), 0), 1)
                filter_graph.append(f"[{input_index}:v]scale={pip_width}:-2,setsar=1[{pip_label}]")
                filter_graph.append(
                    f"[{current_video}][{pip_label}]overlay=x='(W-w)*{px}':y='(H-h)*{py}':"
                    f"enable='between(t,{pip_start},{pip_end})'[{out_label}]"
                )
                current_video = out_label
                input_index += 1

            overlays = payload.get("overlays", [])[:24]
            if overlays:
                from PIL import Image, ImageDraw, ImageFont, ImageOps
                font_paths = [
                    "/System/Library/Fonts/PingFang.ttc",
                    "/System/Library/Fonts/Apple Color Emoji.ttc",
                    "/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc",
                    "C:/Windows/Fonts/msyh.ttc",
                ]

                def overlay_font(size, emoji=False):
                    choices = font_paths[1:] + font_paths[:1] if emoji else font_paths[:1] + font_paths[2:]
                    for font_path in choices:
                        if Path(font_path).is_file():
                            try:
                                return ImageFont.truetype(font_path, size=size)
                            except OSError:
                                continue
                    return ImageFont.load_default()

                for overlay_index, overlay in enumerate(overlays):
                    image = Image.new("RGBA", (width, height), (0, 0, 0, 0))
                    kind = str(overlay.get("type", "text"))
                    cx = min(max(float(overlay.get("x", 0.5)), 0), 1) * width
                    cy = min(max(float(overlay.get("y", 0.5)), 0), 1) * height
                    if kind == "photo":
                        photo_id = int(overlay.get("photo_id", 0))
                        photo_doc = await asyncio.to_thread(get_image_from_mongo, photo_id)
                        if not photo_doc or not photo_doc.get("relative_path"):
                            continue
                        photo_path = _build_photo_path(str(photo_doc["relative_path"]))
                        if not photo_path.is_file():
                            continue
                        with Image.open(photo_path) as source_image:
                            sticker = ImageOps.exif_transpose(source_image).convert("RGBA")
                            sticker.thumbnail((int(width * 0.28), int(height * 0.28)))
                        image.alpha_composite(sticker, (int(cx - sticker.width / 2), int(cy - sticker.height / 2)))
                    else:
                        text = str(overlay.get("text", ""))[:80]
                        if not text:
                            continue
                        emoji = kind == "sticker"
                        font = overlay_font(int(height * (0.075 if emoji else 0.045)), emoji=emoji)
                        draw = ImageDraw.Draw(image)
                        box = draw.textbbox((0, 0), text, font=font, embedded_color=emoji)
                        tw, th = box[2] - box[0], box[3] - box[1]
                        pad_x, pad_y = (24, 14) if not emoji else (5, 5)
                        left, top = int(cx - tw / 2), int(cy - th / 2)
                        style = str(overlay.get("style", "highlight"))
                        if not emoji and style != "plain":
                            fill = (22, 31, 50, 215) if style == "highlight" else (0, 0, 0, 155)
                            draw.rounded_rectangle((left - pad_x, top - pad_y, left + tw + pad_x, top + th + pad_y),
                                                   radius=20, fill=fill)
                        draw.text((left, top), text, font=font,
                                  fill=(255, 255, 255, 255) if not emoji else None,
                                  stroke_width=2 if not emoji else 0,
                                  stroke_fill=(20, 30, 50, 220) if not emoji else None,
                                  embedded_color=emoji)
                    png = work_path / f"overlay-{overlay_index}.png"
                    image.save(png)
                    ffmpeg_args += ["-loop", "1", "-framerate", "30", "-i", str(png)]
                    start = max(0.0, float(overlay.get("start", 0)))
                    end = min(total_duration, float(overlay.get("end", total_duration)))
                    if end <= start:
                        input_index += 1
                        continue
                    out_label = f"v-overlay-{overlay_index}"
                    overlay_input = f"image{overlay_index}"
                    filter_graph.append(f"[{input_index}:v]format=rgba[{overlay_input}]")
                    filter_graph.append(
                        f"[{current_video}][{overlay_input}]overlay=0:0:eof_action=pass:"
                        f"enable='between(t,{start},{end})'[{out_label}]"
                    )
                    current_video = out_label
                    input_index += 1

            audio_track = payload.get("audio")
            audio_output = None
            if isinstance(audio_track, dict) and audio_track.get("id") is not None:
                audio_id = int(audio_track.get("id"))
                audio_item = next((row for row in _load_editor_audio_assets() if int(row.get("id", 0)) == audio_id), None)
                if audio_item:
                    audio_path = AUDIO_DIR / Path(audio_item["stored"]).name
                    if audio_path.is_file():
                        audio_start = min(max(float(audio_track.get("start", 0)), 0), total_duration)
                        audio_end = min(max(float(audio_track.get("end", total_duration)), audio_start), total_duration)
                        audio_duration = audio_end - audio_start
                        if audio_duration > 0:
                            ffmpeg_args += ["-i", str(audio_path)]
                            volume = min(max(float(audio_track.get("volume", 0.85)), 0), 2)
                            delay = int(audio_start * 1000)
                            audio_filter = f"[{input_index}:a]atrim=duration={audio_duration},asetpts=PTS-STARTPTS,volume={volume}"
                            fade_in = min(max(float(audio_track.get("fade_in", 0)), 0), audio_duration / 2)
                            fade_out = min(max(float(audio_track.get("fade_out", 0)), 0), audio_duration / 2)
                            if fade_in > 0:
                                audio_filter += f",afade=t=in:st=0:d={fade_in}"
                            if fade_out > 0:
                                audio_filter += f",afade=t=out:st={max(0, audio_duration - fade_out)}:d={fade_out}"
                            audio_filter += f",adelay={delay}|{delay}[music]"
                            filter_graph.append(audio_filter)
                            filter_graph.append("[0:a][music]amix=inputs=2:duration=first:dropout_transition=2[aout]")
                            audio_output = "aout"

            encoded_output = work_path / "rendered.mp4"
            ffmpeg_args += ["-filter_complex", ";".join(filter_graph), "-map", f"[{current_video}]"]
            ffmpeg_args += ["-map", f"[{audio_output}]" if audio_output else "0:a:0"]
            ffmpeg_args += ["-t", str(total_duration), "-c:v", "libx264", "-preset", "veryfast", "-crf", "21",
                            "-pix_fmt", "yuv420p", "-c:a", "aac", "-ar", "44100", "-ac", "2",
                            "-movflags", "+faststart", str(encoded_output)]
            proc = await asyncio.create_subprocess_exec(
                *ffmpeg_args, stdout=asyncio.subprocess.DEVNULL, stderr=asyncio.subprocess.PIPE
            )
            _, err = await asyncio.wait_for(proc.communicate(), timeout=900)
            if proc.returncode != 0:
                raise HTTPException(status_code=500, detail=f"导出成片失败：{err.decode(errors='replace')[-500:]}")
            if not encoded_output.is_file() or encoded_output.stat().st_size == 0:
                raise HTTPException(status_code=500, detail="导出失败：ffmpeg 没有生成文件")
            await asyncio.to_thread(shutil.copy2, encoded_output, output)
    except asyncio.TimeoutError as exc:
        output.unlink(missing_ok=True)
        raise HTTPException(status_code=504, detail="视频导出超时，请减少片段或缩短时长") from exc
    except Exception:
        output.unlink(missing_ok=True)
        raise

    new_id = max([int(row.get("id", 0)) for row in rows] + [0]) + 1
    raw_name = str(payload.get("filename") or "").strip()
    safe_name = re.sub(r"[<>:/\\|?*\x00-\x1f]", "", raw_name)
    if not safe_name:
        safe_name = "剪辑成片.mp4"
    elif not safe_name.lower().endswith(".mp4"):
        safe_name = f"{safe_name}.mp4"
    result = {"id": new_id, "filename": safe_name, "stored": output.name,
              "url": f"/api/videos/{new_id}/file", "duration": total_duration,
              "width": width, "height": height}
    rows.append(result)
    _save_videos_manifest(rows)
    return result


class AIAutoVideoRequest(BaseModel):
    prompt: str = ""
    photo_ids: List[int] = []
    video_ids: List[int] = []
    auto_pick_photos: bool = True
    max_photos: int = 8
    quality: str = "1080p"
    personality: Optional[str] = "gentle"


@app.post("/api/videos/ai-auto-edit")
async def memoir_video_ai_auto_edit(request: AIAutoVideoRequest):
    """AI 一键成片：按要求挑选/编排照片或视频素材，规划风格、节奏与字幕并直接渲染成片。"""
    return await _ai_plan_and_render_video(
        prompt=request.prompt,
        photo_ids=request.photo_ids,
        video_ids=request.video_ids,
        auto_pick_photos=request.auto_pick_photos,
        max_photos=max(1, min(request.max_photos, 12)),
        quality=request.quality or "1080p",
        personality=request.personality or "gentle",
    )

if os.path.exists(FRONTEND_DIR):
    app.mount("/", StaticFiles(directory=FRONTEND_DIR, html=True), name="static")

if __name__ == "__main__":
    # This is CRITICAL for PyInstaller on Windows to prevent infinite subprocesses.
    multiprocessing.freeze_support()

    # FIX: Re-implement the port discovery logic for Tauri.
    # We need to run the server in a way that we can get the port number.
    
    host = os.getenv("MEMOIRS_HOST", "0.0.0.0").strip() or "0.0.0.0"
    if getattr(sys, 'frozen', False):
        # Desktop bundles can keep their automatic port, while a mobile client
        # can opt into a stable port with MEMOIRS_PORT=8000.
        configured_port = os.getenv("MEMOIRS_PORT", "").strip()
        if configured_port:
            port = int(configured_port)
        else:
            import socket
            with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
                s.bind(('', 0))
                _, port = s.getsockname()
    else:
        # Mobile devices need a LAN-reachable backend, so configure the
        # listen address/port without editing source code.
        port = int(os.getenv("MEMOIRS_PORT", "8000"))

    # Print the port for the Tauri shell to capture. This is the crucial link.
    print(f"PYTHON_BACKEND_PORT:{port}", flush=True)

    # Now run Uvicorn on the specific port we found.
    uvicorn.run(
        app,
        host=host,
        port=port, # Use the dynamically found free port
        reload=False,
        log_level="info"
    )
