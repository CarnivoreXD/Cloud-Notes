"""Cloud Notes - a tiny Flask app that uses AWS Cognito for auth and S3 for storage."""

import json
import os
from functools import wraps
from urllib.parse import urlencode

import boto3
import requests
from flask import Flask, redirect, render_template, request, session, url_for

app = Flask(__name__)
app.secret_key = os.environ.get("SECRET_KEY", "change-me-in-production")

COGNITO_DOMAIN = os.environ.get("COGNITO_DOMAIN", "")
CLIENT_ID = os.environ.get("CLIENT_ID", "")
CLIENT_SECRET = os.environ.get("CLIENT_SECRET", "")
REDIRECT_URI = os.environ.get("REDIRECT_URI", "")
LOGOUT_URI = os.environ.get("LOGOUT_URI", "")
BUCKET = os.environ.get("BUCKET", "")
REGION = os.environ.get("AWS_REGION", "us-west-2")

s3 = boto3.client("s3", region_name=REGION)


def login_required(f):
    @wraps(f)
    def wrapper(*args, **kwargs):
        if "user" not in session:
            return redirect(url_for("login"))
        return f(*args, **kwargs)
    return wrapper


@app.route("/")
def home():
    if "user" in session:
        return redirect(url_for("notes"))
    return render_template("home.html")


@app.route("/login")
def login():
    params = {
        "client_id": CLIENT_ID,
        "response_type": "code",
        "scope": "openid email",
        "redirect_uri": REDIRECT_URI,
    }
    return redirect(f"{COGNITO_DOMAIN}/login?{urlencode(params)}")


@app.route("/callback")
def callback():
    code = request.args.get("code")
    if not code:
        return "Missing code from Cognito", 400

    token_resp = requests.post(
        f"{COGNITO_DOMAIN}/oauth2/token",
        data={
            "grant_type": "authorization_code",
            "client_id": CLIENT_ID,
            "code": code,
            "redirect_uri": REDIRECT_URI,
        },
        auth=(CLIENT_ID, CLIENT_SECRET),
        headers={"Content-Type": "application/x-www-form-urlencoded"},
        timeout=10,
    )
    token_resp.raise_for_status()
    tokens = token_resp.json()

    user_resp = requests.get(
        f"{COGNITO_DOMAIN}/oauth2/userInfo",
        headers={"Authorization": f"Bearer {tokens['access_token']}"},
        timeout=10,
    )
    user_resp.raise_for_status()
    user = user_resp.json()

    session["user"] = {"sub": user["sub"], "email": user.get("email", "")}
    return redirect(url_for("notes"))


@app.route("/logout")
def logout():
    session.clear()
    params = {"client_id": CLIENT_ID, "logout_uri": LOGOUT_URI}
    return redirect(f"{COGNITO_DOMAIN}/logout?{urlencode(params)}")


def _key(user_sub):
    return f"users/{user_sub}/notes.json"


def load_notes(user_sub):
    try:
        obj = s3.get_object(Bucket=BUCKET, Key=_key(user_sub))
        return json.loads(obj["Body"].read())
    except s3.exceptions.NoSuchKey:
        return []


def save_notes(user_sub, notes):
    s3.put_object(Bucket=BUCKET, Key=_key(user_sub),
                  Body=json.dumps(notes), ContentType="application/json")


@app.route("/notes", methods=["GET", "POST"])
@login_required
def notes():
    sub = session["user"]["sub"]
    if request.method == "POST":
        text = request.form.get("note", "").strip()
        if text:
            current = load_notes(sub)
            new_id = max([n["id"] for n in current], default=-1) + 1
            current.append({"id": new_id, "text": text})
            save_notes(sub, current)
        return redirect(url_for("notes"))
    return render_template("notes.html", notes=load_notes(sub),
                           email=session["user"]["email"])


@app.route("/delete/<int:note_id>", methods=["POST"])
@login_required
def delete(note_id):
    sub = session["user"]["sub"]
    current = [n for n in load_notes(sub) if n["id"] != note_id]
    save_notes(sub, current)
    return redirect(url_for("notes"))


@app.route("/health")
def health():
    return "ok", 200


if __name__ == "__main__":
    app.run(host="0.0.0.0", port=8080, debug=True)
