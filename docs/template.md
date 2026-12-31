# Templates

The framework ships two official templates. Choose the one that matches your delivery mode.

| Template | Delivery mode | Best for |
|---|---|---|
| [Codespaces Template](#codespaces-template) | GitHub Codespaces | Labs, workshops, self-paced content delivered via browser Codespace |
| [How to Create Trainings](#app-training-template) | Orbital + Dynatrace app | Scored, interactive trainings rendered inside the Dynatrace product |

---

## Codespaces Template {#codespaces-template}

!!! abstract "The [Enablement Codespaces Template](https://github.com/dynatrace-wwse/enablement-codespaces-template)"
    ![professors](img/dt_professors.png){ align=right ; width="150"}
    The [Enablement Codespaces Template](https://github.com/dynatrace-wwse/enablement-codespaces-template) is a ready-to-use GitHub repository designed to help you create, customize, and deliver hands-on enablements using GitHub Codespaces. It provides a robust starting point for trainers, solution architects, and educators to build interactive learning environments with minimal setup.

---


### 🚀 What is the Codespaces Template?


This template repository offers:

- A pre-configured `.devcontainer` for instant Codespaces launches
- Example documentation and structure for enablement content
- GitHub Actions for CI/CD and documentation deployment
- Integration with Dynatrace and other cloud-native tools
- A clean starting point for your own enablement projects

---

### 📦 Repository Overview

**Main features:**

- **.devcontainer/**: All configuration for Codespaces and local dev containers
- **docs/**: MkDocs-based documentation, ready to extend
- **.github/workflows/**: CI/CD for integration tests and GitHub Pages deployment
- **README.md**: Project overview and quickstart
- **mkdocs.yaml**: Navigation and site configuration


For a complete file and folder breakdown, see the [repository on GitHub](https://github.com/dynatrace-wwse/enablement-codespaces-template).

---


### 📝 How to Use the Template


1. **Create your own enablement repository**
	- Click "Use this template" on [the GitHub repo](https://github.com/dynatrace-wwse/enablement-codespaces-template)
	- Name your new repository and clone it locally
2. **Customize the content**
	- Edit the `docs/` folder to add your enablement instructions, labs, and resources
	- Update `.devcontainer/devcontainer.json` to add dependencies or secrets as needed
3. **Launch in Codespaces**
	- Click the **Code** button in your repo and select "Open with Codespaces"
	- Your environment will be ready in seconds, with all tools and docs pre-installed
4. **Publish documentation**
	- Use the `installMKdocs` function to install MkDocs inside the container and serve the documentation locally on port 8000, making it easy to write and preview your documentation.
	- Push changes to `main` to trigger GitHub Pages deployment (see Actions tab)
	- Your docs will be live at `https://<your-org>.github.io/<your-repo>/`

---

### 📝 TODOs in the Codebase

Throughout the template repository, you will find `TODO` comments in various files. These guide you step-by-step as you create your own enablements—reminding you where to add content, configure secrets, or customize scripts.

**Tip:**
To make working with TODOs easier, install a TODO highlighting extension in VS Code, such as [TODO Highlight](https://marketplace.visualstudio.com/items?itemName=wayou.vscode-todo-highlight) or [TODO Tree](https://marketplace.visualstudio.com/items?itemName=Gruntfuggly.todo-tree). These extensions help you quickly find and manage all TODOs in your project.

By following and resolving these TODOs, you can efficiently adapt the template to your specific enablement scenario.

---


### 🧑‍🏫 Who is this for?

- Trainers and educators creating hands-on labs
- Solution architects building demo environments
- Anyone seeking a fast, reproducible Codespaces-based enablement


---


### 📚 Documentation & Resources

- [Template Repository](https://github.com/dynatrace-wwse/enablement-codespaces-template)
- [How to use the Codespaces Template](https://dynatrace-wwse.github.io/enablement-codespaces-template/)


---

## How to Create Trainings {#app-training-template}

!!! abstract "[How to Create Trainings](https://github.com/dynatrace-wwse/enablement-how-to-create-trainings)"
    A short training about making trainings for the **Dynatrace Enablement App**. It was called *App Training Template* before. Do it once, then fork it as the start of your own.

It covers:

- shared or separate tenants, and personal labs or shared infrastructure
- the parts of a step, and the app's training editor
- checks in the shell and in Grail, questions and solutions
- self-service and workshops
- following learners' progress and helping them in their terminal
- validating and publishing

The lab is a k3d cluster with one demo app. It installs no Dynatrace components.

### 📚 Documentation & Resources

- [The training](https://dynatrace-wwse.github.io/enablement-how-to-create-trainings/)
- [Interactive blocks](https://dynatrace-wwse.github.io/enablement-how-to-create-trainings/04-interactive-blocks/)
- [Automate the environment](https://dynatrace-wwse.github.io/enablement-how-to-create-trainings/02-automation/)
- [How it works: the app, Orbital and the lab](https://dynatrace-wwse.github.io/enablement-how-to-create-trainings/01-how-it-works/)
- [Reference training (kubernetes-101)](https://github.com/dynatrace-wwse/enablement-kubernetes-101)
- [Orbital Platform docs](ops-platform.md)

---

<div class="grid cards" markdown>
- [Let's continue :octicons-arrow-right-24:](framework.md)
</div>
