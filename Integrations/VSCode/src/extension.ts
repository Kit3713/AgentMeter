import * as vscode from "vscode";
import { attach } from "./ui";

export function activate(context: vscode.ExtensionContext): void {
  attach(vscode, context);
}
