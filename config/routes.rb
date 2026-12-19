Rails.application.routes.draw do
  get "up" => "rails/health#show", as: :rails_health_check

  root "projects#index"

  # A project is addressed by its name; a term by its prefixed name (:Customer, owl:Thing).
  resources :projects, only: %i[index show create] do
    member do
      post :import
      get :export
      patch :display # show terms by name or by label
      patch :work_in # work in one ontology of the project, or in all
    end
    resources :entities, only: :show, format: false, constraints: { id: %r{[^/]+} } do
      get :lookup, on: :collection, action: :show # ?term=<http://...> for terms that have no prefixed name
    end
    resources :trees, only: :show # one level of a sidebar tree; id is the tab
    resource :search, only: :show
    resource :review, only: %i[create destroy] # proposed changes, shown as a diff before they are applied
    resources :changes, only: :create do
      post :undo, on: :collection
    end
  end

  # JSON API: the same operations for scripts and agents.
  namespace :api do
    get "config" => "projects#config_info"
    resources :projects, only: %i[index create], param: :project_id do
      member do
        get :tree
        get :ontologies
        get :entity
        get :search
        post :preview
        post :apply
        post :ask
        post :undo
        post :import
        get :export
      end
    end
  end
end
